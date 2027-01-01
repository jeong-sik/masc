(** What a request that no lane table answers does, one run after another: the
    ring it sends, how the walks that took it stand, and what is kept of them.
    The request, its record and the ring table are the host's. The Patchbay's two
    calls are the test's. *)
open Alcotest
module Exact = Masc.Lane_addon_exact
module Rings = Masc.Lane_addon_exact_rings
module Store = Masc.Lane_addon_store
module Types = Masc.Lane_addon_types
module Laws = Patch_walk_laws

let require = function Ok value -> value | Error error -> fail error

let schema =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc [ "question", `Assoc [ "type", `String "string" ] ]
    ; "additionalProperties", `Bool false ]

let package : Types.package =
  { id = "operator-quiz"; revision = "1"; title = "Ring fixture"
  ; ui_category = None; contributions = [ Types.Observe ]; command = [ "unused" ]
  ; directory = "/nonexistent"; skills_directory = None; action_tool = None
  ; state_storage = Types.Ephemeral; tool_invocation = Types.Direct; tool_callers = Types.Any_caller
  ; replacement_check = None; tool_hooks = []; worker_service = Types.Mcp_tools; exported_tools = []
  ; read_tools = []; outputs = []; refresh_policy = Types.Every_hint; model_access = Types.Model_disabled
  ; exact_outputs = [ { Types.name = "author"; description = None; schema; route = Types.Lane_or_patch; request_schema = Types.Package_schema_only } ]
  ; operator_asks = false; web_search = false; shared_storage = false
  ; host_request_listing = Types.One_answer; binding_schema = None
  ; presentation = Masc.Lane_addon_presentation.empty
  ; execution = Types.Container { runtime = Types.Docker; image = "unused"
      ; resources = { cpus = 0.5; memory_bytes = 134217728L; pids = Some 16; max_reply_bytes = 65536 } } }

let declaration_id = "quiz"

let request ?(extra = []) id =
  require
    (Exact.request_of_json
       (`Assoc
          ([ "kind", `String "exact_output"; "request_id", `String id; "output", `String "author"
           ; "messages", `List [ `Assoc [ "role", `String "user"; "text", `String "Write one question." ] ] ]
           @ extra)))

(* A host with a Patchbay the test decides for. *)
type host = {
  store : Store.t;
  config : Masc.Workspace.config;
  mutable rings : Rings.t;
  mutable rung : int list;  (** The number of every ring sent, oldest first. *)
  mutable hears : Rings.ring_result option;  (** [None]: the pass has not ended. *)
  mutable stands : (string * Rings.walk_reading) list;  (** Each walk by its id. *)
  mutable saves : int;  (** Patches saved or deleted. *)
  mutable time : float;
}

let with_host f =
  let dir = Filename.temp_dir "lane-exact-rings-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    Eio_main.run (fun _env ->
      f { store = Store.create ~root:(Filename.concat dir "retained")
        ; config = Masc.Workspace.default_config dir
        ; rings = Rings.create (); rung = []; hears = None; stands = []; saves = 0; time = 0. }))

let walk walk_id : Exact.patch_walk_ref = { patch_id = "quiz-room"; walk_id }

(* The walks hear every ring from now on, and stand like this. *)
let walks host stands =
  host.stands <- stands;
  host.hears <-
    (match stands with
     | [] -> Some Rings.No_walk_listens
     | (first, _) :: rest -> Some (Rings.Reached (walk first, List.map (fun (id, _) -> walk id) rest)))

let no_table ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
  Error Exact.Lane_unconfigured

(* One host cycle's run of the request. *)
let run ?(runner = no_table) ?(package = package) host (original : Exact.request) =
  let port =
    { Rings.ring = (fun asked ~on_done ->
        host.rung <- host.rung @ [ asked.Rings.ring ];
        Option.iter on_done host.hears;
        Ok ())
    ; read = (fun _ walk -> List.assoc walk.Exact.walk_id host.stands) } in
  let asked ~ring =
    { Rings.config = host.config; run_id = "quiz-world"; installation_id = declaration_id
    ; request_id = original.request_id; output_id = original.output
    ; request_digest = Exact.digest original; ring } in
  require
    (Exact.run_with ~ended:(fun attempt -> Rings.Ran attempt)
       ~without_table:(Rings.run host.rings ~port ~routes_generation:(fun () -> host.saves)
         ~now:(fun () -> host.time) ~heard:ignore ~asked)
       ~store:host.store ~declaration_id ~package ~runner original)

let kept host (original : Exact.request) field =
  match require (Store.load_exact_request host.store ~declaration_id ~request_id:original.request_id) with
  | Some record -> Yojson.Safe.Util.member field record
  | None -> `Null
let attempts host original = match kept host original "attempts" with `List attempts -> List.length attempts | _ -> 0

(* What a run came to, as the host names it. *)
let came_to = function
  | Rings.Ran (Exact.Final final) -> Exact.final_status final
  | Rings.Ran (Exact.Not_final reason) -> Exact.not_final_reason reason
  | Rings.Awaiting wait -> Rings.ring_wait_reason wait
let runs host original expected =
  List.iteri (fun i expected ->
    check string (Printf.sprintf "run %d" (i + 1)) expected (came_to (run host original))) expected
let rung host expected = check (list int) "the rings sent" expected host.rung
let beat host = Rings.release_for_beat host.rings

let good = Rings.Ended (Rings.Answer {|{"question":"Q?"}|})
let fenced = Rings.Ended (Rings.Answer "```json\n{\"question\":\"Q?\"}\n```")
let stopped stop = Rings.Ended (Rings.Unusable (Rings.Stopped stop))
let too_large = Rings.Ended (Rings.Too_large Exact.Context_overflow)
let crashed = Rings.Ended (Rings.Again Rings.Walk_error)
let refused = Rings.Ended Rings.Refused

let test_a_walk_answers_the_request () = with_host (fun host ->
  let original = request "answered" in
  walks host [ "grader", Rings.Still_running ];
  runs host original [ "patch_walk_ringing"; "patch_walk_awaited"; "patch_walk_awaited" ];
  rung host [ 1 ];
  check int "a wait writes nothing" 0 (attempts host original);
  (* The server starts again. The walk's receipt is found by the same ring. *)
  host.rings <- Rings.create ();
  runs host original [ "patch_walk_ringing"; "patch_walk_awaited" ];
  rung host [ 1; 1 ];
  walks host [ "grader", good ];
  (match run host original with
   | Rings.Ran (Exact.Final (Exact.Call_final (Exact.Answered { answered_by; output; usage = _ }))) ->
     check bool "the walk is named" true (answered_by = Exact.Patch_walk (walk "grader"));
     check bool "with its answer" true
       (Yojson.Safe.equal (Exact.checked_json output) (`Assoc [ "question", `String "Q?" ]))
   | (Rings.Ran _ | Rings.Awaiting _) as other -> failf "expected an answer, got %s" (came_to other));
  check bool "nothing is left waiting" false (Rings.any host.rings);
  runs host original [ "answered" ];
  rung host [ 1; 1 ];
  check int "one attempt filled it" 1 (attempts host original))

(* The host is woken by the end of a walk its request still waits for, and by no
   other: not before the ring has reached it, and not once the request is over. *)
let test_a_reached_walk_is_awaited_until_the_request_ends () = with_host (fun host ->
  let original = request "awaited" in
  let awaited label expected =
    check (list bool) label expected
      (List.map (fun id -> Rings.awaits host.rings (walk id)) [ "first"; "second"; "elsewhere" ]) in
  runs host original [ "patch_walk_ringing" ];
  awaited "the ring has reached no walk yet" [ false; false; false ];
  host.rings <- Rings.create ();
  walks host [ "first", stopped Laws.Stop_withheld; "second", Rings.Still_running ];
  runs host original [ "patch_walk_ringing"; "patch_walk_awaited" ];
  awaited "both walks it reached, also the one that ended" [ true; true; false ];
  walks host [ "first", stopped Laws.Stop_withheld; "second", good ];
  runs host original [ "answered" ];
  awaited "nothing once the request has its answer" [ false; false; false ])

(* Each case is every walk of one ring and what the request ends with. *)
let test_ends_that_the_same_input_repeats_end_the_request () = with_host (fun host ->
  List.iteri (fun i (label, stands, expected) ->
    let original = request (Printf.sprintf "end-%d" i) in
    let sent = List.length host.rung in
    walks host stands;
    ignore (run host original : Rings.ran);
    check string label expected (came_to (run host original));
    check int (label ^ ": one ring") (sent + 1) (List.length host.rung))
    [ "a fenced answer is not JSON", [ "a", fenced ], "invalid_output"
    ; "an answer off the schema", [ "a", Rings.Ended (Rings.Answer {|{"question":1}|}) ], "invalid_output"
    ; "a blocked answer", [ "a", Rings.Ended (Rings.Unusable (Rings.Blocked Laws.Off_instructions)) ], "invalid_output"
    ; "a withheld answer", [ "a", stopped Laws.Stop_withheld ], "invalid_output"
    ; "an answer cut for repeating", [ "a", stopped Laws.Stop_repeating ], "invalid_output"
    ; "an output limit", [ "a", fenced; "b", stopped Laws.Stop_output_limit ], "output_limit_reached"
    ; "a size refusal", [ "a", stopped Laws.Stop_output_limit; "b", too_large ], "input_refused"
    ; "an answer beside them", [ "a", too_large; "b", good ], "answered"
    ; "an answer while another runs", [ "a", Rings.Still_running; "b", good ], "answered" ])

(* The names decide, so the same walks give the same answer on every reading. *)
let test_one_of_two_answers_is_taken_by_name () = with_host (fun host ->
  List.iteri (fun i order ->
    let original = request (Printf.sprintf "two-answers-%d" i) in
    walks host (List.map (fun id -> id, good) order);
    ignore (run host original : Rings.ran);
    match run host original with
    | Rings.Ran (Exact.Final (Exact.Call_final (Exact.Answered { answered_by; output = _; usage = _ }))) ->
      check bool "the first name" true (answered_by = Exact.Patch_walk (walk "abe"))
    | (Rings.Ran _ | Rings.Awaiting _) as other -> failf "expected an answer, got %s" (came_to other))
    [ [ "abe"; "zoe" ]; [ "zoe"; "abe" ] ])

let test_a_ring_is_over_when_all_its_walks_are () = with_host (fun host ->
  let original = request "two-walks" in
  walks host [ "fast", crashed; "slow", Rings.Still_running ];
  runs host original [ "patch_walk_ringing"; "patch_walk_awaited" ];
  rung host [ 1 ];
  (* One of them may answer another time, so the bad answer ends nothing. *)
  walks host [ "fast", crashed; "slow", fenced ];
  runs host original [ "patch_walk_unanswered" ];
  beat host;
  runs host original [ "patch_walk_ringing" ];
  rung host [ 1; 2 ];
  walks host [ "fast", good; "slow", fenced ];
  runs host original [ "answered" ])

(* The end of a walk wakes the host, and one cycle runs every open request. Two
   requests whose walks keep failing must not ring each other on. *)
let test_failing_walks_are_asked_once_a_beat () = with_host (fun host ->
  let first = request "fails" and second = request "fails-too" in
  walks host [ "grader", crashed ];
  let cycle expected =
    runs host first [ expected ];
    runs host second [ expected ] in
  cycle "patch_walk_ringing";
  rung host [ 1; 1 ];
  List.iter cycle [ "patch_walk_unanswered"; "patch_walk_unanswered"; "patch_walk_unanswered" ];
  rung host [ 1; 1 ];
  check (list int) "each end is written once" [ 1; 1 ] [ attempts host first; attempts host second ];
  beat host;
  List.iter cycle [ "patch_walk_ringing"; "patch_walk_unanswered"; "patch_walk_unanswered" ];
  rung host [ 1; 1; 2; 2 ];
  (* A provider's time that is over when the walk is read is no other rule. *)
  let held = request "held-until-now" in
  host.time <- 5.;
  walks host [ "grader", Rings.Ended (Rings.Held { until = 5. }) ];
  runs host held [ "patch_walk_ringing"; "patch_walk_unanswered"; "patch_walk_unanswered" ];
  rung host [ 1; 1; 2; 2; 1 ])

let test_a_stated_time_is_waited_for () = with_host (fun host ->
  let held = Rings.Ended (Rings.Held { until = 100. }) in
  let original = request "held" in
  walks host [ "later", Rings.Ended (Rings.Held { until = 200. }); "sooner", held; "set-up", refused ];
  runs host original [ "patch_walk_ringing"; "patch_walk_unanswered"; "patch_walk_held"; "patch_walk_held" ];
  rung host [ 1 ];
  host.time <- 100.;
  runs host original [ "patch_walk_ringing" ];
  rung host [ 1; 2 ];
  let saved = request "held-and-saved" in
  host.time <- 0.;
  runs host saved [ "patch_walk_ringing"; "patch_walk_unanswered"; "patch_walk_held" ];
  host.saves <- host.saves + 1;
  runs host saved [ "patch_walk_ringing" ];
  rung host [ 1; 2; 1; 2 ])

let test_a_refused_walk_waits_for_a_saved_patch () = with_host (fun host ->
  let original = request "refused" in
  walks host [ "grader", refused ];
  runs host original
    [ "patch_walk_ringing"; "patch_walk_unanswered"; "patch_walk_refused"; "patch_walk_refused" ];
  check int "it is written once" 1 (attempts host original);
  host.saves <- host.saves + 1;
  (* A patch saved after the ring and before its walks are read is not lost. *)
  runs host original [ "patch_walk_ringing" ];
  host.saves <- host.saves + 1;
  runs host original [ "patch_walk_unanswered"; "patch_walk_ringing" ];
  rung host [ 1; 2; 3 ])

let test_a_request_nothing_listens_to_waits_for_a_cable () = with_host (fun host ->
  let original = request "no-cable" in
  walks host [];
  runs host original
    [ "patch_walk_ringing"; "lane_unconfigured"; "lane_unconfigured"; "lane_unconfigured" ];
  rung host [ 1 ];
  check int "it is written once" 1 (attempts host original);
  walks host [ "grader", good ];
  host.saves <- host.saves + 1;
  runs host original [ "patch_walk_ringing"; "answered" ];
  rung host [ 1; 1 ];
  let raced = request "cable-before-the-look" in
  walks host [];
  runs host raced [ "patch_walk_ringing" ];
  walks host [ "grader", good ];
  host.saves <- host.saves + 1;
  runs host raced [ "patch_walk_ringing"; "answered" ];
  check int "and nothing was written of the old patches" 1 (attempts host raced);
  let refuses = request ~extra:[ "unconfigured", `String "refuse" ] "will-not-wait" in
  walks host [];
  runs host refuses [ "patch_walk_ringing"; "not_allowed" ];
  check bool "a refused request waits for nothing" false (Rings.any host.rings))

let test_an_unheard_ring_is_sent_again () = with_host (fun host ->
  let original = request "unheard" in
  host.hears <- Some (Rings.Unheard Rings.No_walk_took);
  runs host original
    [ "patch_walk_ringing"; "patch_walk_unheard"; "patch_walk_unheard" ];
  rung host [ 1 ];
  beat host;
  runs host original [ "patch_walk_ringing"; "patch_walk_unheard" ];
  rung host [ 1; 1 ];
  check int "it writes nothing" 0 (attempts host original);
  walks host [ "grader", good ];
  host.saves <- host.saves + 1;
  runs host original [ "patch_walk_ringing"; "answered" ];
  rung host [ 1; 1; 1 ])

let test_a_receipt_that_cannot_be_read_is_read_again () = with_host (fun host ->
  let original = request "unreadable" in
  let error = Patch_walk_store_error.Io { path = "receipt.json"; detail = "busy" } in
  walks host [ "grader", Rings.Unreadable_now error ];
  runs host original [ "patch_walk_ringing"; "patch_walk_unreadable"; "patch_walk_unreadable" ];
  walks host [ "grader", good ];
  runs host original [ "answered" ];
  rung host [ 1 ])

(* A result that comes after the patches changed says nothing of the ring that
   was sent since. *)
let test_a_late_result_is_of_its_own_ring () = with_host (fun host ->
  let original = request "late" in
  let late = ref ignore in
  let port =
    { Rings.ring = (fun _ ~on_done -> late := on_done; Ok ())
    ; read = (fun _ _ -> fail "no walk was reached") } in
  let ring () =
    let asked ~ring =
      { Rings.config = host.config; run_id = "quiz-world"; installation_id = declaration_id
      ; request_id = original.request_id; output_id = original.output
      ; request_digest = Exact.digest original; ring } in
    require
      (Exact.run_with ~ended:(fun attempt -> Rings.Ran attempt)
         ~without_table:(Rings.run host.rings ~port ~routes_generation:(fun () -> host.saves)
           ~now:(fun () -> host.time) ~heard:ignore ~asked)
         ~store:host.store ~declaration_id ~package ~runner:no_table original) in
  check string "the first ring" "patch_walk_ringing" (came_to (ring ()));
  let first = !late in
  Rings.keep_only host.rings [];
  host.saves <- host.saves + 1;
  check string "the request is listed again and rung" "patch_walk_ringing" (came_to (ring ()));
  first Rings.No_walk_listens;
  check string "the old answer is not taken" "patch_walk_ringing" (came_to (ring ()));
  !late (Rings.Unheard Rings.No_walk_took);
  check string "the new one is" "patch_walk_unheard" (came_to (ring ())))

let test_patch_only_respects_live_tables () = with_host (fun host ->
  let output = { (List.hd package.exact_outputs) with route = Types.Patch_only } in
  let package = { package with exact_outputs = [output] } in
  walks host [ "grader", good ];
  List.iteri (fun i unavailable ->
    let runner ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
      Error unavailable in
    check string "never bypass the table" "not_allowed"
      (came_to (run ~package ~runner host (request (Printf.sprintf "declared-%d" i)))))
    [ Exact.Lane_off; Exact.No_admitted_slots; Exact.Every_slot_held { until = 5. } ];
  rung host [];
  let asked = request "use-patch" in
  check string "no table" "patch_walk_ringing" (came_to (run ~package host asked));
  check string "a walk answered" "answered" (came_to (run ~package host asked));
  check string "a walk answer can be replayed" "answered" (came_to (run ~package host asked));
  rung host [1])

let test_only_a_missing_table_rings () = with_host (fun host ->
  walks host [ "grader", good ];
  List.iteri (fun i (unavailable, expected) ->
    let runner ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
      Error unavailable in
    check string expected expected
      (came_to (run ~runner host (request (Printf.sprintf "table-%d" i)))))
    [ Exact.Lane_off, "lane_off"
    ; Exact.No_admitted_slots, "no_admitted_slots"
    ; Exact.Every_slot_held { until = 5. }, "every_slot_held" ];
  rung host [])

let () =
  Alcotest.run "lane add-on exact rings"
    [ ( "rings",
        [ test_case "a walk answers the request" `Quick test_a_walk_answers_the_request
        ; test_case "a reached walk is awaited until the request ends" `Quick
            test_a_reached_walk_is_awaited_until_the_request_ends
        ; test_case "ends that the same input repeats end the request" `Quick
            test_ends_that_the_same_input_repeats_end_the_request
        ; test_case "one of two answers is taken by name" `Quick test_one_of_two_answers_is_taken_by_name
        ; test_case "a ring is over when all its walks are" `Quick test_a_ring_is_over_when_all_its_walks_are
        ; test_case "failing walks are asked once a beat" `Quick test_failing_walks_are_asked_once_a_beat
        ; test_case "a stated time is waited for" `Quick test_a_stated_time_is_waited_for
        ; test_case "a refused walk waits for a saved patch" `Quick test_a_refused_walk_waits_for_a_saved_patch
        ; test_case "a request nothing listens to waits for a cable" `Quick
            test_a_request_nothing_listens_to_waits_for_a_cable
        ; test_case "an unheard ring is sent again" `Quick test_an_unheard_ring_is_sent_again
        ; test_case "a receipt that cannot be read is read again" `Quick
            test_a_receipt_that_cannot_be_read_is_read_again
        ; test_case "a late result is of its own ring" `Quick test_a_late_result_is_of_its_own_ring
        ; test_case "only a missing table rings" `Quick test_only_a_missing_table_rings
        ; test_case "a patch-only output respects live lane tables" `Quick test_patch_only_respects_live_tables ] ) ]
