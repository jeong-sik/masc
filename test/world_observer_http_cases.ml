open Alcotest
module Json = Yojson.Safe.Util

let field name item = Json.(member name item |> to_string)
let entries key item = Json.(member key item |> to_list)
let ids key item = List.map Json.to_int (entries key item)
let numbers key item = List.map (fun row -> Json.(member "n" row |> to_int)) (entries key item)
let refs ns = "sources", `List (List.map (fun n -> `Int n) ns)
let reply fields = 200, Exact_output_fixture.openai_response (`Assoc fields)
let select ns = reply [ refs ns ]
let narrate text ns = reply [ "text", `String text; refs ns ]
let review verdict = reply [ "verdict", `String verdict ]
let supported = review "supported"
let too_large = 413, {|{"error":{"message":"fixture refusal","type":"invalid_request_error"}}|}

let row ?next ?(text = "기록") kind state title =
  let link = match next with None -> [] | Some n -> [ "next", `Int n ] in
  `Assoc
    ([ "kind", `String kind; "state", `String state; "title", `String title; "text", `String text ] @ link)
;;

let scene ?(mode = "observe") ?(question = `Null) ?(focus = `Null) ?compare_to ?period ?matches
      ?missing ?(incomplete = []) ?outside_view rows =
  let comparison = match compare_to with None -> [] | Some n -> [ "compare_to", `Int n ] in
  let picked = match matches with None -> [] | Some n -> [ "memory_matches", `Int n ] in
  let limits = match outside_view with None -> [] | Some rows -> [ "outside_view", `List rows ] in
  let range = match period with
    | None -> []
    | Some (lo, hi) ->
      let gap = match missing with Some n -> [ "missing_evidence", `Int n ] | None -> [] in
      [ "memory_range", `Assoc ([ "from_unix", `Float lo; "to_unix", `Float hi ] @ gap) ]
  in
  Yojson.Safe.to_string
    (`Assoc
       ([ "mode", `String mode; "theme", `String "사관"; "question", question; "focus", focus
        ; "evidence", `List rows; "incomplete", `List (List.map (fun k -> `String k) incomplete)
        ] @ comparison @ range @ limits @ picked))
;;

let check_response_scope input schema =
  let properties = Json.member "properties" schema in
  let number name row = Json.(member name row |> to_int) in
  let bounds row = number "minimum" row, number "maximum" row in
  let citations () =
    let sources = Json.member "sources" properties in
    check string "sources are an array" "array" (field "type" sources);
    let items = Json.member "items" sources in
    check string "positions are integers" "integer" (field "type" items);
    check bool "a source cannot count twice" true Json.(member "uniqueItems" sources |> to_bool);
    let lengths minimum maximum =
      check (pair int int) "number of citations in this request" (minimum, maximum)
        (number "minItems" sources, number "maxItems" sources)
    in
    items, Json.member "contains" sources, lengths
  in
  match field "stage" input with
  | "select" ->
    let items, _, lengths = citations () in
    let page = numbers "catalog" input in
    lengths 0 (List.length page);
    check (pair int int) "a split page uses the original positions"
      (List.hd page, List.hd (List.rev page)) (bounds items)
  | "narrate" ->
    let items, required, lengths = citations () in
    check int "a narrator supplies text" 1 (number "minLength" (Json.member "text" properties));
    let seen = List.sort Int.compare (numbers "evidence" input) in
    check (list int) "only records sent to this narrator" seen (ids "enum" items);
    (match Json.member "compare_to" input, Json.member "focus" input, Json.member "memory_matches" input with
     | `Int _, _, _ -> lengths 2 2
     | _, `Int n, _ ->
       lengths 1 (List.length seen);
       check (pair int int) "the pinned record is required" (n, n) (bounds required)
     | _, _, `Int last ->
       lengths 1 (List.length seen);
       check (pair int int) "a linked objection alone does not answer a search" (1, last) (bounds required)
     | _ -> lengths 1 (List.length seen))
  | "review" ->
    check (list string) "only a verdict is requested" ["verdict"] (List.map fst (Json.to_assoc properties));
    check (list string) "the only review outcomes" ["supported"; "unsupported"; "insufficient"]
      (Json.filter_string (entries "enum" (Json.member "verdict" properties)))
  | _ -> fail "unexpected stage"
;;

let sent call =
  check bool "the observer never gets tools" true (List.mem (Json.member "tools" call) [ `Null; `List [] ]);
  let users = List.filter (fun row -> Json.member "role" row = `String "user") (entries "messages" call) in
  let content user =
    match Json.member "content" user with
    | `String text -> text
    | `List parts -> String.concat "" (List.map (field "text") parts)
    | _ -> fail "no observation"
  in
  let words, instruction = match List.map content users with
    | [words; instruction] -> words, instruction
    | _ -> fail "expected an observation and the Exact response instruction"
  in
  check bool "no secret crossed the provider boundary" false
    (String_util.contains_substring words "synthetic-private");
  let input = Yojson.Safe.from_string words in
  let start = String.index instruction '{' in
  let schema = Yojson.Safe.from_string (String.sub instruction start (String.length instruction - start)) in
  check_response_scope input schema;
  input
;;

let written = function
  | Ok x -> x
  | Error error -> fail (Masc.World_memory_db.error_to_string error)
;;

let change (fact : Masc.World_memory_types.world_fact) =
  `Assoc [ "kind", `String "memory"; "seq", `Int fact.updated_seq ]
;;

let current (fact : Masc.World_memory_types.world_fact) =
  `Assoc [ "kind", `String "memory"; "fact_id", `String fact.fact_id; "revision", `Int fact.revision ]
;;

type scenario = Admission | Selection | Memory | Sources | Progress | Waiting | Expiry of (unit -> unit)

(* Both model candidates use this seat. Observe the real scheduler while
   another caller owns it, including while the client is still connected. *)
let with_seat test =
  let module Slots = Masc.Exact_lane_slots in
  let module Admission = Llm_provider.Provider_admission in
  let order = Runtime_order_slots.resolve ~order:None |> Result.get_ok in
  let slot = List.hd (Slots.of_resolved_lane order) in
  let config =
    match Slots.seats ~admission_class:Llm_provider.Admission_class.Standard slot with
    | Seats_of (Admission.Endpoint_seats config) -> config
    | Seats_of (Scheduler_seats _) | Refused_before_seat -> fail "expected a published HTTP slot"
  in
  let usage () = Option.get (Admission.snapshot_for ~config) in
  let clock = Option.get (Eio_context.get_clock_opt ()) in
  let queued n =
    Eio.Time.with_timeout_exn clock Exact_output_fixture.fixture_wait_seconds (fun () ->
      let rec await () =
        if (usage ()).queue_length <> n then (Eio.Fiber.yield (); await ())
      in
      await ())
  in
  let hold use =
    Admission.with_admission ~config (fun () ->
      use ();
      check int "the other request still has its permit" 1 (usage ()).active)
  in
  test ~hold ~queued ~queue_length:(fun () -> (usage ()).queue_length);
  check int "all permits returned" 0 (usage ()).active
;;

let disconnect_while_waiting ~stream body =
  with_seat (fun ~hold ~queued ~queue_length:_ -> hold (fun () ->
    let closing = ref false in
    let on_frame name payload =
      check (option string) "no terminal frame while the only seat is held" (Some "progress") name;
      if field "activity" payload = "waiting" then (
        check string "the pinned request waits to narrate" "narrate" (field "stage" payload);
        queued 1;
        closing := true)
    in
    stream ~disconnect:(fun () -> !closing) ~on_frame body;
    check bool "closed while the request was queued" true !closing;
    queued 0))
;;

(* Do not yield the permit to a stale question. For an unrelated write
   the caller does hand it back and the same question must finish. *)
let while_waiting ~stream ~change ~expect body =
  with_seat (fun ~hold ~queued ~queue_length ->
    let held, occupy = Eio.Promise.create () and finished, release = Eio.Promise.create () in
    let changed = ref false and terminal = ref None in
    let on_frame event payload =
      check bool "no frame after the terminal result" true (Option.is_none !terminal);
      if !changed && expect = `Closed then fail "frame sent after losing the session";
      match event with
      | Some "progress" ->
        if field "activity" payload = "waiting" then (
          queued 1;
          check bool "one wait for the original question" false !changed;
          changed := true;
          change ();
          if expect = `Answer then Eio.Promise.resolve release ())
      | Some "refused" ->
        check int "re-read the scene before asking again" 409 Json.(member "status" payload |> to_int);
        terminal := Some `Refused
      | Some "answer" -> terminal := Some `Answer
      | Some _ | None -> fail "unexpected frame while waiting"
    in
    Eio.Fiber.both
      (fun () -> hold (fun () -> Eio.Promise.resolve occupy (); Eio.Promise.await finished))
      (fun () ->
        Eio.Promise.await held;
        stream ~disconnect:(fun () -> false) ~on_frame body;
        check bool "change took place in the queue" true !changed;
        (* A valid session whose record changed can receive a refusal.
           A lost session must receive nothing, including no refusal. *)
        let actual = Option.value !terminal ~default:`Closed in
        let outcome = function `Answer -> "answer" | `Refused -> "refused" | `Closed -> "closed" in
        check string "outcome after the change" (outcome expect) (outcome actual);
        check int "no waiter left when the stream ends" 0 (queue_length ());
        if expect <> `Answer then Eio.Promise.resolve release ()))
;;

let run scenario ~(fx : Masc_test_rbac_fixture.t) ~base_path ~serve ~configure ~ask ~stream =
  let calls = ref [] and remaining = ref [] in
  let on_response = ref (fun _ -> ()) in
  let endpoint =
    serve (fun _ body ->
      calls := Yojson.Safe.from_string body :: !calls;
      !on_response (List.length !calls);
      match !remaining with
      | response :: rest -> remaining := rest; response
      | [] -> reply [])
  in
  configure endpoint;
  let request status body responses =
    calls := [];
    remaining := responses;
    let actual, answer = ask body in
    check int (Yojson.Safe.to_string answer) status actual;
    let requests = List.rev !calls in
    check int "only required calls reached the provider" (List.length responses) (List.length requests);
    if status <> 200 then check bool "a refused draft stays private" true (Json.member "text" answer = `Null);
    answer, List.map sent requests
  in
  let put ?(keeper = "writer") ?(scope = "workspace") ?(now = 201.)
      ?(source_fact_ids = ["local-fact"]) fact_id claim =
    Masc.World_memory_facts.put ~base_path ~now ~actor:keeper ~fact_id ~claim ~scope
      ~category:Fact ~facets:[] ~lifecycle:Working
      ~provenance:(Proposed_by { keeper_id = keeper; source_fact_ids; board_threads = [] })
    |> written
  in
  (* The World fact keeps its wording and revision while the source
     classification changes in a different store. *)
  let source_fixture () =
    let module Ledger = Masc.Workspace_memory_ledger in
    let original keeper_id claim : Ledger.pending_fact =
      { fact = Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim }; claim }
    in
    let first = original "writer" "synthetic-private early sailing" in
    let id = Masc.Keeper_memory_os_types.memory_id_of_claim first.claim in
    let fact = put ~source_fact_ids:[id] "wf-departure" "오전에 출항합니다" in
    let save ?(owner = "writer") ~disputed () =
      let second = original owner "synthetic-private late sailing" in
      let create, attach =
        if disputed then Ledger.Create_conflict "synthetic-private dispute", Ledger.Join_new_conflict first.fact
        else Ledger.Create_claim first.claim, Ledger.Join_new_claim first.fact
      in
      let assignments : Ledger.assignment list =
        [ { fact = first.fact; decision = create }; { fact = second.fact; decision = attach } ] in
      match Ledger.apply Ledger.empty ~selected:[first; second] assignments with
      | Error error -> fail (Ledger.apply_error_to_string error)
      | Ok ledger ->
        (match Ledger.save ~base_path ledger with Ok () -> () | Error detail -> fail detail)
    in
    fact, id, save
  in
  let versions = Array.init 8 (fun i -> put "wf-harbor" (Printf.sprintf "항구 %d" (i + 1))) in
  let memory n = change versions.(n - 1) in
  let board = row "board" "public" "광장" in
  let compare first second = scene ~focus:(`Int 1) ~compare_to:second [ first; memory 8 ] in
  let pinned = scene ~focus:(`Int 2) [ board; memory 8 ] in
  let guide = "harbour-guide" in
  let guide_readers () =
    let id = "keeper-guide" in
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
      ~keeper_id:id ~engine_name:guide;
    let keeper_id = Authz_types.Keeper_id.of_string id |> Result.get_ok in
    fun readers ->
      match Authz_keeper.set_readers fx.zone ~user_id:fx.worker_user_id ~keeper_id readers with
      | Ok () -> ()
      | Error error -> fail (Authz_keeper.error_detail error)
  in
  let add_shared_keeper () =
    let share = guide_readers () in
    share Authz_keeper_event.Shared_pool;
    put ~keeper:guide "wf-lantern" "새 등불을 켰습니다", (fun () -> share Authz_keeper_event.Owner_only)
  in
  match scenario with
  | Expiry expire ->
    while_waiting ~stream ~change:expire ~expect:`Closed (scene ~focus:(`Int 1) [board]);
    check int "the expired session sent nothing" 0 (List.length !calls)
  | Waiting ->
    let focus fact = scene ~focus:(`Int 1) [current fact] in
    let reading = focus versions.(7) in
    let unrelated () = ignore (put "wf-other" "다른 항구") in
    remaining := [narrate "항구" [1]; supported];
    while_waiting ~stream ~change:unrelated ~expect:`Answer reading;
    check int "unrelated write allowed narration and review" 2 (List.length !calls);
    calls := [];
    let revise () = ignore (put "wf-harbor" "항구가 닫혔습니다") in
    while_waiting ~stream ~change:revise ~expect:`Refused reading;
    let source, revoke = add_shared_keeper () in
    while_waiting ~stream ~change:revoke ~expect:`Refused (focus source);
    let observed, _, save = source_fixture () in
    save ~disputed:false ();
    while_waiting ~stream ~change:(save ~disputed:true) ~expect:`Refused (focus observed);
    let sign_out () =
      let session = Authz_browser_session.Cookie.session_id fx.admin_session in
      match Authz_browser_session.sign_out fx.zone ~user_id:fx.admin_user_id session with
      | Ok () -> ()
      | Error error -> fail (Authz_write.error_detail error)
    in
    while_waiting ~stream ~change:sign_out ~expect:`Closed (scene ~focus:(`Int 1) [board]);
    check int "none of the retired questions reached a model" 0 (List.length !calls)
  | Progress ->
    disconnect_while_waiting ~stream pinned;
    check int "no provider call on disconnect" 0 (List.length !calls);
    (* The provider cannot answer a step until its actual requesting
       event has reached the HTTP client. Buffering all progress until
       publication would leave the two sides waiting for each other. *)
    let run ?(before_reply = ignore) body replies =
      calls := [];
      remaining := replies;
      let delivered = Eio.Stream.create (List.length replies) in
      let terminal = ref None and observed = ref [] in
      let on_frame event payload =
        check bool "no frame after a terminal result" true (Option.is_none !terminal);
        match event with
        | Some "progress" ->
          check (list string) "no prompts, source or draft in progress" ["activity"; "stage"]
            (List.map fst (Json.to_assoc payload) |> List.sort String.compare);
          if field "activity" payload = "requesting" then
            Eio.Stream.add delivered (field "stage" payload)
        | Some ("answer" | "refused" as kind) -> terminal := Some (kind, payload)
        | Some _ | None -> fail "unexpected observation frame"
      in
      on_response := (fun _ ->
        let stage = Eio.Stream.take delivered in
        before_reply stage;
        observed := stage :: !observed);
      stream ~disconnect:(fun () -> false) ~on_frame body;
      on_response := ignore;
      let stages = List.rev_map (fun call -> field "stage" (sent call)) !calls in
      check (list string) "the progress names the calls made" stages (List.rev !observed);
      check int "one series of calls" (List.length replies) (List.length !calls);
      stages, Option.get !terminal
    in
    let stages, (kind, story) = run (scene [board; memory 8])
        [ select [2]; narrate "항구" [2]; supported ] in
    check (list string) "the catalog is selected first" ["select"; "narrate"; "review"] stages;
    check string "only the supported story is published" "answer" kind;
    check (list int) "the original source number" [2] (ids "sources" story);
    let stages, (kind, refusal) = run pinned
        [ narrate "미공개 초안" [2]; review "unsupported" ] in
    check (list string) "a pinned question omits selection" ["narrate"; "review"] stages;
    check string "a negative review is terminal" "refused" kind;
    check int "same refusal as JSON" 409 Json.(member "status" refusal |> to_int);
    check bool "never expose the rejected draft" false
      (String_util.contains_substring (Yojson.Safe.to_string refusal) "미공개 초안");
    (* Only the source's readership changes. The administrator still
       owns the HTTP stream and the reviewer still returns support. *)
    let source, revoke = add_shared_keeper () in
    let before_reply stage = if stage = "review" then revoke () in
    let stages, (kind, refusal) = run ~before_reply (scene ~focus:(`Int 1) [ current source ])
        [ narrate "검토받은 비공개 답" [1]; supported ] in
    check (list string) "revoked only after starting review" ["narrate"; "review"] stages;
    check string "even a supported answer requires current access" "refused" kind;
    check int "reader lost access to a source" 409 Json.(member "status" refusal |> to_int);
    check bool "no supported draft after losing the source" false
      (String_util.contains_substring (Yojson.Safe.to_string refusal) "검토받은 비공개 답")
  | Admission ->
    List.iter
      (fun body -> ignore (request 400 body []))
      [ "{}"; scene []; scene ~focus:(`Int 3) [ board ]; scene [ row "private" "sent" "letter" ]
      ; scene [ row "board" "direct" "letter" ]; scene [ row "board" "unlisted" "letter" ]
      ; scene [ row "goal" "free-form" "status" ]; scene [ row "task" "executing" "wrong kind" ]
      ; scene [ row "turn" "completed" "state from another source" ]
      ; scene [ row "candle" "running" "state from another source" ]
      ; scene ~mode:"imagine" [ board ]; compare board 2; compare (memory 7) 1; compare (memory 7) 3
      ; scene [ row ~next:2 "turn" "waiting" "dawn"; memory 8 ]
      ; scene [ row ~next:2 "task" "done" "work" ]
      ; scene [ row "memory" "updated" "a browser cannot supply a memory" ]
      ; scene [ `Assoc [ "kind", `String "memory"; "seq", `Int versions.(0).updated_seq;
                        "title", `String "injected heading" ] ]
      ; scene [ `Assoc [ "kind", `String "memory"; "seq", `Int versions.(0).updated_seq;
                        "current_revision", `Int 1 ] ]
      ; scene [ memory 7; memory 7 ]; scene [ current versions.(7); memory 8 ]
      ; scene ~focus:(`Int 1) ~compare_to:2 [ memory 8; memory 7 ]
      ; scene ~period:(202., 201.) [ memory 8 ]
      ; scene ~period:(200., 201.) [ current versions.(7) ]
      ; scene ~period:(200., 201.) ~focus:(`Int 1) [ memory 8 ]
      ];
    let period = 200.5, 201. in
    let all = Array.to_list versions |> List.map change in
    let rest = List.filteri (fun i _ -> i <> 3) all in
    ignore (request 409 (scene ~period rest) []);
    ignore (request 409 (scene ~period [ board ]) []);
    ignore (request 409 (scene ~period:(201.25, 202.) all) []);
    let other = put ~now:200.25 "wf-older" "previous period" in
    ignore (request 409 (scene ~period (change other :: rest)) []);
    (* Advancing the clock must not extend a period the reader saw earlier. *)
    on_response := (function
      | 1 -> ignore (put ~now:201.125 "wf-new" "after this reading")
      | _ -> ());
    let _, calls = request 200 (scene ~period all) [ select [ 8 ]; narrate "항구 8" [ 8 ]; supported ] in
    let catalog = entries "catalog" (List.hd calls) in
    check (list int) "the retained period uses the active revision from the same read"
      (List.map (fun _ -> 8) all)
      (List.map (fun row -> Json.(member "current_revision" row |> to_int)) catalog);
    List.iter (fun input ->
      let bounds = Json.member "memory_range" input in
      check (float 0.) "the exact lower bound" (fst period) Json.(member "from_unix" bounds |> to_number);
      check (float 0.) "the original upper bound" (snd period) Json.(member "to_unix" bounds |> to_number);
      check int "ledger evidence gaps" 0 Json.(member "missing_evidence" bounds |> to_int)) calls;
    on_response := (function
      | 1 -> ignore (put ~now:200.5 "wf-earlier" "new evidence at the inclusive lower bound")
      | _ -> ());
    ignore (request 409 (scene ~period all) [ select [ 8 ] ]);
    on_response := ignore;
    (* An earlier date can have a later sequence. A record without the
       evidence to show it counts as a gap, never as an observable instant. *)
    let gap = put ~now:300. "wf-gap" "absent from the period's evidence" in
    let late = put ~now:302.25 "wf-late" "the newest observation" in
    let early = put ~now:301.125 "wf-early" "the first observation" in
    let module Db = Masc.World_memory_db in
    Db.write ~base_path ~now:304. ~actor:"fixture" (fun db ->
      Db.Sql.run db ~operation:"simulate a historical gap"
        "DELETE FROM world_change_evidence WHERE seq = ?1" [ Db.int gap.updated_seq ]) |> written;
    let period = 298., 303. in
    let rows = [ change late; change early ] in
    ignore (request 400 (scene ~period ~missing:(-1) rows) []);
    ignore (request 409 (scene ~period ~missing:0 rows) []);
    let _, calls = request 200 (scene ~period ~missing:1 rows)
        [ select [ 1 ]; narrate "마지막에 기록된 관측" [ 1 ]; supported ] in
    List.iter (fun input ->
      let bounds = Json.member "memory_range" input in
      check int "one unavailable change" 1 Json.(member "missing_evidence" bounds |> to_int);
      check int "earliest visible instant independent of selection" 301125
        Json.(member "first_change_ms" bounds |> to_int);
      check int "latest visible instant independent of sequence" 302250
        Json.(member "last_change_ms" bounds |> to_int);
      check (list string) "the server adds memory to the incomplete sources" [ "memory" ]
        (Json.filter_string (entries "incomplete" input))) calls;
    let _, calls = request 200 (scene ~period:(299., 300.) [ board ])
        [ select [ 1 ]; narrate "광장" [ 1 ]; supported ] in
    List.iter (fun input ->
      let bounds = Json.member "memory_range" input in
      check int "an older client still gets the actual gap count" 1
        Json.(member "missing_evidence" bounds |> to_int);
      check bool "the period edges do not stand in for observations" true
        (List.for_all (fun key -> Json.member key bounds = `Null) [ "first_change_ms"; "last_change_ms" ])) calls;
    let limit = Env_config_runtime.Transport.max_body_bytes_env in
    Masc_test_deps.with_process_env limit None (fun () ->
      Masc_test_deps.with_saved_value limit (string_of_int (String.length pinned - 1)) (fun () ->
        ignore (request 413 pinned [])))
  | Selection ->
    (* Read the contract the dashboard receives, then send exactly that
       many Unicode scalar values through the mounted observer. *)
    let published =
      Masc_test_graphql.handle_query ~config:(Workspace_utils.default_config base_path)
        ~caller:(Masc_test_deps.operator_caller ()) ~reads_keeper:(Fun.const true)
        ~query:"{ worldMemory { observerLimits { questionChars excerptChars } } }" ()
    in
    let limits = Yojson.Safe.from_string published.body |> Json.member "data"
      |> Json.member "worldMemory" |> Json.member "observerLimits" in
    let limit name = Json.member name limits |> Json.to_int in
    let repeat n s = String.concat "" (List.init n (fun _ -> s)) in
    let question = repeat (limit "questionChars") "🌊" in
    let excerpt = limit "excerptChars" in
    let observation text = scene ~focus:(`Int 1) ~question:(`String text)
        [ row ~text:(repeat (excerpt + 1) "항") "board" "public" "항구" ] in
    ignore (request 400 (observation (question ^ "?")) []);
    let _, sent = request 200 (observation question) [ narrate "관측 내용" [ 1 ]; supported ] in
    List.iter (fun input ->
      check bool "the complete question reached the model" true (String.equal question (field "question" input));
      let entry = List.hd (entries "evidence" input) in
      check int "the published excerpt allowance includes the suffix" excerpt
        (String_util.utf8_length (field "text" entry));
      check bool "the model sees that data was omitted" true (Json.member "text_truncated" entry = `Bool true))
      sent;
    let long =
      Yojson.Safe.to_string
        (`Assoc [ "password", `String ("synthetic-private" ^ String.make 800 'x'); "topic", `String "open-topic" ])
    in
    let imagine =
      scene ~mode:"imagine" ~question:(`String "바뀐다면?") ~focus:(`Int 2)
        [ row ~text:long "board" "public" long; memory 8 ]
    in
    let answer, sent = request 200 imagine [ narrate "두 번째 장면" [ 2; 1 ]; supported ] in
    check string "the answering model" "openrouter.z-ai-glm-5.3-flash" (field "runtime_id" answer);
    check string "the reviewing model" "openrouter.z-ai-glm-5.3-flash" (field "reviewer_runtime_id" answer);
    check (list string) "no selection vote on a pinned question" [] (Json.filter_string (entries "selector_runtime_ids" answer));
    check (list int) "citation order" [ 2; 1 ] (ids "sources" answer);
    (match sent with
     | [ draft; judge ] ->
       check string "imagine arrived at review" "imagine" (field "mode" judge);
       check (list int) "direct reading" [ 1; 2 ] (numbers "evidence" draft);
       let post = List.hd (entries "evidence" draft) in
       List.iter (fun name ->
         check bool "mask before fitting" true (String_util.contains_substring (field name post) "open-topic"))
         [ "title"; "text" ];
       check (list int) "review follows citations" [ 2; 1 ] (numbers "evidence" judge)
     | _ -> fail "expected a direct reading and a review");
    List.iter
      (fun ns ->
        let invalid = narrate "invented" ns in
        ignore (request 503 pinned [ invalid; invalid ]))
      [ [ 1 ]; [ 2; 3 ]; [ 2; 2 ]; [] ];
    ignore (request 503 pinned
      [ narrate "\u{3000}" [2]; reply ["text", `String "draft"; refs [2]; "extra", `Bool true] ]);
    let compared, _ =
      request 200 (compare (memory 7) 2) [ narrate "one side" [ 1 ]; narrate "both" [ 1; 2 ]; supported ]
    in
    check (list int) "comparison needs both endpoints" [ 1; 2 ] (ids "sources" compared);
    check string "one-sided draft advanced to the next model" "openrouter.deepseek-deepseek-v4-flash"
      (field "runtime_id" compared);
    (* A full question with the relevant path well past the first screen. The
       unchosen details take the scene beyond 64 KiB and never leave the host. *)
    let quiet = List.init 100 (fun i ->
      row ~text:(String.make 700 'p') "goal" "completed" (Printf.sprintf "goal-%d" i)) in
    let limit kind gap = `Assoc [ "kind", `String kind; "read_gap", gap ] in
    let older = limit "board" (`Bool true) and ended = limit "task" (`Bool false) in
    List.iter (fun outside_view ->
      ignore (request 400 (scene ~incomplete:[ "board"; "memory" ] ~outside_view [ board ]) []))
      [ [ ended ]; [ limit "memory" (`Bool false) ]; [ limit "board" (`String "false") ]
      ; [ older; limit "board" (`Bool false) ] ];
    let whole =
      scene ~question:(`String "바다 팀은 무슨 일을 해?") ~incomplete:[ "board"; "task" ]
        ~outside_view:[ older; ended ]
        (quiet @ [ row ~next:102 "turn" "tool" "tide"; row ~next:103 "task" "in_progress" "등불"
                 ; row "goal" "executing" "야간 운항" ])
    in
    let answer, sent =
      request 200 whole [ select [ 101 ]; narrate "항구" [ 103; 101 ]; supported ]
    in
    check (list int) "follow both real links" [ 101; 102; 103 ] (ids "selected" answer);
    check (list int) "preserve original numbers" [ 103; 101 ] (ids "sources" answer);
    (match sent with
     | [ choose; draft; judge ] ->
       let catalog = entries "catalog" choose in
       check int "every visible heading reached selection" 103 (List.length catalog);
       check bool "the catalog has no excerpts" true (List.for_all (fun r -> Json.member "text" r = `Null) catalog);
       check (list int) "only selected records and their links reach narration" [ 101; 102; 103 ] (numbers "evidence" draft);
       check (list int) "the reviewer sees only actually cited records" [ 103; 101 ] (numbers "evidence" judge);
       check string "review sees what the model wrote" "항구" (field "draft" judge);
       check string "state is independent of commentary" "executing" (field "state" (List.hd (entries "evidence" judge)));
       List.iter (fun input ->
         check (list string) "source gaps" [ "board"; "task" ] (Json.filter_string (entries "incomplete" input));
         let read_gap kind =
           entries "outside_view" input |> List.find (fun row -> field "kind" row = kind)
           |> Json.member "read_gap" |> Json.to_bool
         in
         check bool "older Board posts as well as an unreadable source" true (read_gap "board");
         check bool "a current Task window with no read error" false (read_gap "task");
         let goals = List.filter (fun r -> field "kind" r = "goal") (entries "counts" input) in
         let count state = List.find (fun r -> field "state" r = state) goals |> Json.member "count" |> Json.to_int in
         check int "completed in the whole read" 100 (count "completed");
         check int "executing in the whole read" 1 (count "executing"))
         sent
     | _ -> fail "expected selection, narration and review");
    ignore (request 409 whole [ select [] ]);
    ignore (request 503 whole [ select [ 104 ]; select [ 1; 1 ] ]);
    let outside = narrate "not selected" [ 1 ] in
    ignore (request 503 whole [ select [ 103 ]; outside; outside ]);
    let wrong = narrate "야간 운항이 완료됐습니다." [ 103 ] in
    List.iter (fun verdict ->
      let _, calls = request 409 whole [ select [ 103 ]; wrong; review verdict ] in
      check (list string) "do not shop for another verdict" [ "select"; "narrate"; "review" ] (List.map (field "stage") calls))
      [ "unsupported"; "insufficient" ];
    ignore (request 503 whole [ select [ 103 ]; wrong; review "unknown"; review "unknown" ]);
    let pages = scene [ board; memory 3; memory 4; memory 5 ] in
    let sparse, _ =
      request 200 pages
        [ select [1; 4]; narrate "not in this selection" [2]; narrate "r5" [4]; supported ]
    in
    check (list int) "a hole between selected positions is not a citation" [4] (ids "sources" sparse);
    let answer, sent =
      request 200 pages
        [ too_large; too_large; select []; select [ 4 ]; narrate "r5" [ 4 ]; supported ]
    in
    check (list int) "a page cannot renumber the last record" [ 4 ] (ids "sources" answer);
    (match sent with
     | _ :: _ :: left :: right :: _ ->
       check (list int) "first portion" [ 1; 2 ] (numbers "catalog" left);
       check (list int) "rest of the catalog" [ 3; 4 ] (numbers "catalog" right)
     | _ -> fail "the refused input was not split");
    ignore (request 503 pages [ too_large; too_large; select [ 3 ]; select [ 3 ] ]);
    (* A valid selection on the left must never become a partial answer if
       the other page fails, even when it names positions from the left. *)
    ignore (request 503 pages [ too_large; too_large; select [ 2 ]; select [ 1 ]; select [ 1 ] ]);
    ignore (request 413 (scene [ board ]) [ too_large; too_large ]);
    ignore (request 413 pages [ select [ 1 ]; too_large; too_large ])
  | Memory ->
    let other = put "wf-other" "항구 7" in
    let private_ = put ~scope:"keeper:writer" "wf-private" "personal" in
    let denied = put ~keeper:"unregistered" "wf-denied" "not shared with this reader" in
    ignore (request 400 (compare (change other) 2) []);
    List.iter (fun item -> ignore (request 409 (scene [ item ]) []))
      [ change private_; current private_; change denied; current denied; current versions.(6) ];
    let _, sent = request 200 (compare (memory 7) 2) [ narrate "바뀌었습니다." [ 1; 2 ]; supported ] in
    List.iter (fun input ->
      let rows = entries "evidence" input in
      check (list string) "original two sentences in order" [ "항구 7"; "항구 8" ]
        (List.map (field "title") rows);
      check (list int) "the stored revisions" [ 7; 8 ]
        (List.map (fun row -> Json.(member "revision" row |> to_int)) rows);
      check (list int) "both records point to the same readable edition" [8; 8]
        (List.map (fun row -> Json.(member "current_revision" row |> to_int)) rows)) sent;
    let active = versions.(7) in
    let just_active = scene ~focus:(`Int 1) [ current active ] in
    let whole = scene [ current active; current other; board ] in
    let matches = scene ~matches:1 in
    List.iter (fun body -> ignore (request 400 body []))
      [ scene ~matches:0 [memory 1]; scene ~matches:2 [memory 1]
      ; scene ~matches:1 ~focus:(`Int 1) [memory 1]
      ; scene ~matches:1 ~period:(200., 202.) [memory 1]
      ; matches [board]; matches [memory 1; memory 2]
      ; matches [current active; memory 1] ];
    List.iter (fun rows -> ignore (request 409 (matches rows) []))
      [ [current private_]; [change denied]; [current versions.(6)]; [current active; current other] ];
    let receipt, subset = request 200 (scene ~matches:2 [memory 3; memory 7])
        [ select [2]; narrate "항구 7" [2]; supported ] in
    check (list int) "only the selected historical address has an edition in the answer"
      [2] (numbers "memory_editions" receipt);
    let edition = List.hd (entries "memory_editions" receipt) in
    check (pair int int) "the browser can verify both sides of the comparison"
      (7, 8) Json.(member "revision" edition |> to_int, member "current_revision" edition |> to_int);
    (match subset with
     | [ choose; draft; judge ] ->
       check (list string) "only chosen changes reach selection" ["항구 3"; "항구 7"]
         (List.map (field "title") (entries "catalog" choose));
       List.iter (fun row ->
         check int "a prior version can now have a different active revision" 8
           Json.(member "current_revision" row |> to_int);
         check bool "the active statement is not a substitute for the selected one" true
           (field "title" row <> active.claim))
         (entries "catalog" choose @ entries "evidence" draft @ entries "evidence" judge);
       List.iter (fun prompt ->
         check bool "the model is told this is a selection without period coverage" true
           (Json.member "memory_matches" prompt = `Int 2 && Json.member "memory_range" prompt = `Null))
         subset;
       List.iter (fun prompt ->
         check (list int) "the selected change keeps its original number" [2] (numbers "evidence" prompt))
         [draft; judge]
     | _ -> fail "expected selection, draft and review of the chosen changes");
    let _, calls = request 200 (matches [current active]) [select [1]; narrate "항구 8" [1]; supported] in
    check (list string) "another visible memory stays outside this question" [active.claim]
      (List.map (field "title") (entries "catalog" (List.hd calls)));
    (* The records have no stored relation. The reviewer must see a possible
       qualification without treating it as either proof or a known dispute. *)
    let _, sent = request 409 whole
        [ select [ 1; 2; 3 ]; narrate "기억은 모두 항구 8을 가리킵니다." [ 1 ]; review "insufficient" ] in
    (match sent with
     | [ _; _; judge ] ->
       check (list int) "the reported source stays separate" [ 1 ] (numbers "evidence" judge);
       check (list int) "review includes the other selected memory but no uncited Board post"
         [ 2 ] (numbers "other_memory" judge);
       check bool "no invented contradiction between unlinked memories" true
         (Json.member "counterevidence" judge = `Null)
     | _ -> fail "the omitted observation should reach review");
    let report, _ = request 200 whole
        [ select [ 1; 2 ]; narrate "한 기록에는 항구 8이 있습니다." [ 1 ]; supported ] in
    check (list int) "the reader can inspect an uncited memory" [ 2 ] (ids "reviewed_memory" report);
    check (list int) "review context is not a citation" [ 1 ] (ids "sources" report);
    let report, sent = request 200 whole
        [ select [ 1 ]; narrate "항구 8이 기록됐습니다." [ 1 ]; supported ] in
    check (list int) "nothing outside the selection is shown as reviewed" [] (ids "reviewed_memory" report);
    check bool "the reviewer cannot see the unselected text" true
      (List.for_all (fun input -> Json.member "other_memory" input = `Null) sent);
    (* Both revisions stay the same. A new direct objection must nevertheless
       stop review of a draft that never saw the second memory. *)
    let conflict = ref None in
    on_response := (function
      | 1 ->
        conflict := Some (Masc.World_memory_facts.add_edge ~base_path ~now:202. ~actor:"writer"
          ~from_fact_id:active.fact_id ~to_fact_id:other.fact_id ~kind:Contradicts
          ~reason:(String.concat " " (List.init 50 (fun i -> Printf.sprintf "Conflicting observation %d." i))) |> written)
      | _ -> ());
    ignore (request 409 just_active [ narrate "혼자 남은 기록" [ 1 ] ]);
    on_response := ignore;
    ignore (request 409 just_active []);
    ignore (request 409 (scene [ current active ]) []);
    ignore (request 409 (matches [current active]) []);
    let neighbourhood = matches [current active; current other] in
    let report, calls = request 200 neighbourhood [select [1]; narrate "검토할 기록" [1]; supported] in
    (match calls with
     | [ choose; draft; judge ] ->
       check (list int) "a linked memory is not an independent match" [1] (numbers "catalog" choose);
       check (list int) "the draft still reads the objection" [1; 2] (numbers "evidence" draft);
       check (list int) "the reviewer must receive the uncited objection" [2]
         (numbers "counterevidence" judge);
       check (list int) "the reader can inspect the objection" [2] (ids "reviewed_memory" report)
     | _ -> fail "expected the matching memory and its objection");
    ignore (request 503 neighbourhood [select [2]; select [2]]);
    ignore (request 503 neighbourhood [select [1]; narrate "무관한 답" [2]; narrate "무관한 답" [2]]);
    let edge = match !conflict with Some edge -> edge | None -> fail "edge write did not run" in
    let dated = `Assoc [ "kind", `String "memory"; "seq", `Int edge.created_seq ] in
    let _, sent = request 200 (scene [ dated; memory 8; row "candle" "disabled" "유통량" ])
        [ select [ 1 ]; narrate "두 관측이 다릅니다." [ 1 ]; supported ] in
    List.iter (fun input ->
      let rows =
        if field "stage" input = "select" then (
          let catalog = entries "catalog" input in
          check string "the prior claim can inform selection" versions.(6).claim
            (field "previous_claim" (List.nth catalog 1));
          catalog)
        else entries "evidence" input
      in
      let row = List.hd rows in
      check string "the raw from statement" active.claim (field "title" row);
      check string "the dated opposing statement" other.claim (field "opposing_claim" row);
      if field "stage" input = "select" then
        check bool "the selector did not receive the reason" true (Json.member "text" row = `Null)
      else
        check bool "the free-form reason is marked as an excerpt" true
          (Json.member "text_truncated" row = `Bool true)) sent;
    let _, sent = request 200 whole [ select [ 1 ]; narrate "충돌하는 기록" [ 1; 2 ]; supported ] in
    (match sent with
     | [ choose; draft; judge ] ->
       let offered = List.hd (entries "catalog" choose) in
       check string "the active statement" "항구 8" (field "title" offered);
       check (list string) "proposers without local ids" [ "writer" ] (Json.filter_string (entries "supporters" offered));
       check bool "store identifiers stay local" true
         (List.for_all (fun json -> Json.member "fact_id" json = `Null) (entries "catalog" choose));
       check (list int) "contradicting claim follows selection" [ 1; 2 ] (numbers "evidence" draft);
       let edge = List.hd (entries "relations" (List.hd (entries "evidence" judge))) in
       check string "the ledger relation" "contradicts" (field "kind" edge)
     | _ -> fail "expected current facts and the recorded contradiction");
    let _, sent = request 409 whole
        [ select [ 1 ]; narrate "모두 동의합니다." [ 1 ]; review "insufficient" ] in
    (match sent with
     | [ _; _; judge ] ->
       check (list int) "the draft cited only the first claim" [ 1 ] (numbers "evidence" judge);
       check (list int) "the reviewer still sees the opposing claim" [ 2 ]
         (numbers "counterevidence" judge);
       check bool "the objection was sent once" true (Json.member "other_memory" judge = `Null)
     | _ -> fail "expected a review of the one-sided claim");
    (* Withdrawal between two calls must prevent the next dispatch, even when
       a draft would have received a valid citation and verdict. *)
    on_response := (function 1 -> ignore (put ~scope:"keeper:writer" active.fact_id "now private") | _ -> ());
    ignore (request 409 whole [ select [ 1 ] ]);
    ignore (request 409 (scene [ memory 7 ]) []);
    on_response := (function 2 -> ignore (put other.fact_id "new wording") | _ -> ());
    ignore (request 409 (scene ~focus:(`Int 1) [ current other ])
      [ narrate "이전 문장" [ 1 ]; supported ]);
    on_response := ignore;
    (* The two legal claims share a long prefix. The only thing that
       distinguishes them is the last sentence. *)
    let berths = List.init 45 (fun i -> Printf.sprintf "Berth %d opens at noon." (i + 1))
        |> String.concat " " in
    let prior = put "wf-rule" (berths ^ " Closed on Sundays.") in
    let rule = put prior.fact_id (berths ^ " Also open on Sundays.") in
    let _, sent = request 200 (scene [ change rule ])
        [ select [ 1 ]; narrate "일요일에도 개방합니다." [ 1 ]; supported ] in
    List.iter (fun input ->
      let key = if field "stage" input = "select" then "catalog" else "evidence" in
      let row = List.hd (entries key input) in
      check string "the exception remained in the new version" rule.claim (field "title" row);
      check string "the old restriction remained distinct" prior.claim (field "previous_claim" row)) sent;
    let unrelated () = put other.fact_id "unrelated edit" in
    let added () = put "wf-notice" "Today's weather" in
    let start = put other.fact_id "unrelated notice" in
    let scene_at_selection = scene [ current rule; current start ] in
    on_response := (function
      | 1 -> ignore (unrelated ())
      | 2 -> ignore (added ())
      | _ -> ());
    let answer, calls = request 200 scene_at_selection
      [ select [ 1 ]; narrate "일요일도 개방" [ 1 ]; supported ] in
    check (list int) "an unrelated edit does not cancel the chosen rule" [ 1 ] (ids "selected" answer);
    List.iter (fun call ->
      let count = List.hd (entries "counts" call) in
      check int "counts stay attached to the original read" 2 (Json.(member "count" count |> to_int))) calls;
    let fresh = scene [ current rule; current (unrelated ()); current (added ()) ] in
    on_response := (function
      | 1 ->
        let new_fact = put "wf-new-warning" "Sundays are for maintenance" in
        ignore (Masc.World_memory_facts.add_edge ~base_path ~now:220. ~actor:"writer"
          ~from_fact_id:new_fact.fact_id ~to_fact_id:rule.fact_id ~kind:Contradicts ~reason:"closed"
          |> written)
      | _ -> ());
    ignore (request 409 fresh [ select [ 1 ] ]);
    on_response := ignore;
    let warning = put "wf-new-warning" "Maintenance notice" in
    let opening = put "wf-entry" "Open on Sunday" in
    let unrelated = put "wf-ferry" "Ferry service" in
    ignore (request 409 (scene ~matches:2 [current opening; current rule]) []);
    let chosen = [current opening; current rule; current warning] in
    ignore (request 409 (scene ~matches:2 (chosen @ [current unrelated])) []);
    let _, calls = request 200 (scene ~matches:2 chosen)
        [select [2]; narrate "일요일 정비 공지도 있습니다." [2; 3]; supported] in
    (match calls with
     | [ choose; draft; _ ] ->
       check (list int) "only matches can start a selection" [1; 2] (numbers "catalog" choose);
       check (list int) "only the selected match and its objection reach the draft" [2; 3]
         (numbers "evidence" draft)
     | _ -> fail "expected a neighbourhood for the selected match");
    on_response := (function
      | 1 -> ignore (put warning.fact_id "A different maintenance notice")
      | _ -> ());
    ignore (request 409 (scene ~matches:2 chosen) [select [2]]);
    (* Neither the sequence nor the recorded statement moves. The other
       side of a claim about its current edition can change at any stage. *)
    on_response := ignore;
    let first = put ~now:400. "wf-crossing" "Foot traffic" in
    let address = change first in
    let reading = scene ~focus:(`Int 1) [address] in
    on_response := (function
      | 1 -> ignore (put ~now:401. first.fact_id "No crossing")
      | _ -> ());
    ignore (request 409 (scene ~matches:1 [address]) [select [1]]);
    on_response := (function
      | 2 -> ignore (put ~now:402. first.fact_id "One direction only")
      | _ -> ());
    ignore (request 409 reading [narrate "No longer this edition." [1]; supported]);
    on_response := ignore;
    let retired =
      Masc.World_memory_facts.transition ~base_path ~now:403. ~actor:"writer" ~fact_id:first.fact_id
        ~to_lifecycle:Molted ~reason:"retired" |> written in
    let _, calls = request 200 (scene ~focus:(`Int 1) ~compare_to:2 [address; change retired])
        [narrate "The original crossing rule was withdrawn." [1; 2]; supported] in
    List.iter (fun prompt ->
      let rows = entries "evidence" prompt in
      check (list string) "a missing current reference alone is not a retraction"
        ["added"; "retracted"] (List.map (field "state") rows);
      check (list string) "each record keeps its own wording"
        ["Foot traffic"; "One direction only"] (List.map (field "title") rows);
      List.iter (fun row ->
        check bool "explicitly no readable active edition" true
          (List.assoc_opt "current_revision" (Json.to_assoc row) = Some `Null)) rows) calls
  | Sources ->
    let observed, local_id, save = source_fixture () in
    let chosen = scene ~matches:1 [current observed] in
    let claims = [select [1]; narrate "오전 출항이 기록됐습니다." [1]; supported] in
    let observe expected =
      let receipt, sent = request 200 chosen claims in
      let verify items =
        match items with
        | [item] ->
          check string "source classification at this read" expected (field "curator_sources" item);
          check int "the observation stays with the requested version" observed.revision
            Json.(member "revision" item |> to_int);
          check bool "no relation invented" true (Json.member "relations" item = `Null)
        | _ -> fail "expected one source classification"
      in
      check (list int) "the receipt identifies a selected current source" [1]
        (numbers "memory_classifications" receipt);
      verify (entries "memory_classifications" receipt);
      List.iter (fun prompt ->
        let key = if field "stage" prompt = "select" then "catalog" else "evidence" in
        verify (entries key prompt);
        check bool "no internal IDs, ledger wording or private observations at the model" false
          (List.exists (String_util.contains_substring (Yojson.Safe.to_string prompt))
             [local_id; "synthetic-private"; observed.fact_id])) sent
    in
    save ~disputed:true ();
    observe "in_conflict";
    let past, prompts = request 200 (scene ~focus:(`Int 1) [change observed])
        [narrate "출항 시각을 기록했습니다." [1]; supported] in
    check bool "today's classification does not rewrite history" true
      (entries "memory_classifications" past = []
       && List.for_all (fun prompt -> List.for_all (fun record ->
            not (List.mem_assoc "curator_sources" (Json.to_assoc record))) (entries "evidence" prompt)) prompts);
    save ~owner:"unregistered" ~disputed:true ();
    observe "unresolved";
    save ~disputed:false ();
    observe "one_claim";
    on_response := (function 1 -> save ~disputed:true () | _ -> ());
    ignore (request 409 chosen [select [1]]);
    on_response := (function 3 -> save ~disputed:false () | _ -> ());
    ignore (request 409 chosen claims);
    on_response := ignore;
    (* Neither ledger changes. A new grant makes a dispute visible,
       then revoking it after review must still stop publication. *)
    let share = guide_readers () in
    save ~owner:guide ~disputed:true ();
    observe "unresolved";
    on_response := (function 1 -> share Authz_keeper_event.Shared_pool | _ -> ());
    ignore (request 409 chosen [select [1]]);
    on_response := ignore;
    observe "in_conflict";
    on_response := (function 3 -> share Authz_keeper_event.Owner_only | _ -> ());
    ignore (request 409 chosen claims);
    on_response := ignore;
    observe "unresolved";
    (* An unreadable file must not turn a prior receipt into a grant. *)
    save ~disputed:false ();
    let directory = Masc.Workspace_memory_ledger.directory ~base_path in
    on_response := (function
      | 2 -> Fs_compat.save_file (Filename.concat directory "ledger.json") "{broken"
      | _ -> ());
    ignore (request 409 chosen [select [1]; narrate "오전 출항입니다." [1]])
;;
