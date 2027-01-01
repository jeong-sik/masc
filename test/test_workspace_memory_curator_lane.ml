open Alcotest
open Masc
module Curator = Server_workspace_memory_curator
module Ledger = Workspace_memory_ledger
module Inputs = Workspace_memory_inputs
module Log_store = Workspace_memory_log
module Current = Keeper_memory_os_current
module Types = Keeper_memory_os_types
module F = Exact_output_fixture
module Rbac = Masc_test_rbac_fixture

let get = function Ok value -> value | Error detail -> fail detail

let notify_rewrite ~keepers_dir ~keeper_id ~before ~after ~effects =
  let module Commits = Keeper_memory_commit_notifications in
  Commits.notify_ordinary ~keepers_dir ~keeper_id ~before:(Some before) ~after
    (Commits.rewrite ~before ~after ~effects)
;;
let member = Yojson.Safe.Util.member
let () = Mirage_crypto_rng_unix.use_default ()

let commit_facts ?(personal = []) ~base_path ~keeper_id claims =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  let now = 1_700_000_000. in
  let previous = get (Current.read_for_keepers_dir ~keepers_dir ~keeper_id) in
  let revision =
    match previous with
    | None -> 1
    | Some current -> current.revision + 1
  in
  let previous_facts =
    match previous with
    | None -> []
    | Some current -> current.facts
  in
  let observed claim =
    Types.observed ~claim ~category:Types.Fact ~now
      ~origin:{ kind = Types.Authored; trace_id = "curator-test-fixture" }
  in
  let private_observation claim =
    let account = Option.get (Connector_account_ref.discord_user "900000000000000001") in
    let scope = get (Connector_memory_scope.of_json (`Assoc [
      "account", Connector_account_ref.to_json account;
      "destination", `Assoc ["kind", `String "discord"; "channel_id", `String "900000000000000002";
                             "guild_id", `String "900000000000000003"] ])) in
    let info = Option.get (Types.personal_observation ~scope ~message_ids:["900000000000000004"]) in
    { (observed claim) with basis = Types.Observed (Types.Personal info) }
  in
  let facts = List.map observed claims @ List.map private_observation personal in
  let prev_ids = List.map Types.memory_id previous_facts in
  let next_ids = List.map Types.memory_id facts in
  let added = List.filter (fun f -> not (List.mem (Types.memory_id f) prev_ids)) facts in
  let removed =
    List.filter (fun f -> not (List.mem (Types.memory_id f) next_ids)) previous_facts
  in
  let retained = List.length facts - List.length added in
  let snapshot : Current.t =
    { revision
    ; updated_at = now
    ; source = { kind = Current.Librarian; trace_id = "curator-test-fixture" }
    ; facts
    ; change = { added; removed; retained; invalidated = [] }
    }
  in
  Fs_compat.save_file_atomic_strict
    (Current.path_for_keepers_dir ~keepers_dir ~keeper_id)
    (Yojson.Safe.pretty_to_string (Current.to_json snapshot) ^ "\n")
  |> get;
  Keeper_memory_commit_notifications.notify_committed
    { keepers_dir = Unix.realpath keepers_dir
    ; keeper_id
    ; store = Keeper_memory_commit_notifications.Ordinary
    ; revision
    }
;;

let await_owner clock condition =
  Eio.Time.with_timeout_exn clock F.fixture_wait_seconds (fun () ->
    let rec loop () =
      if condition () then () else (Eio.Fiber.yield (); loop ())
    in
    loop ())
;;

let curator_lane_id = Standalone_lane.to_id Standalone_lane.Workspace_memory_curator

let publish_lane ?(lane_id = curator_lane_id) ?runtime_observations ?body_timeouts base_path urls =
  let slots =
    List.mapi (fun i url -> { F.id = "candidate-" ^ string_of_int i; base_url = url }) urls
  in
  ignore
    (F.publish_registry
       ?runtime_observations
       ~lane_id
       ~slot_ids:(List.map (fun (s : F.target_fixture) -> s.id) slots)
       (F.resolver_snapshot ?body_timeouts ~source:base_path slots))
;;

let with_fixture f =
  let base_path = Filename.temp_dir "curator-standalone-owner-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Masc_test_deps.with_workspace base_path (fun () ->
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Eio_guard.enable ();
          Eio.Switch.on_release sw Eio_guard.disable;
          Fs_compat.set_fs (Eio.Stdenv.fs env);
          Masc_test_deps.init_eio_clock env;
          Process_eio.init
            ~cwd_default:(Eio.Stdenv.cwd env)
            ~proc_mgr:(Eio.Stdenv.process_mgr env)
            ~clock:(Eio.Stdenv.clock env);
          Fun.protect
            ~finally:(fun () ->
              Mcp_subscriptions.reset_for_test ();
              Process_eio.reset_for_testing ();
              Fs_compat.clear_fs ())
            (fun () ->
              Eio_context.with_test_env
                ~sw
                ~net:(Eio.Stdenv.net env)
                ~clock:(Eio.Stdenv.clock env)
                ~mono_clock:(Eio.Stdenv.mono_clock env)
                (fun () ->
                  let prompts_dir =
                    if Sys.file_exists "config/prompts" then
                      "config/prompts"
                    else
                      "../config/prompts"
                  in
                  Prompt_registry.set_markdown_dir prompts_dir;
                  Prompt_defaults.init ();
                  Prompt_registry.clear_prompt_override Prompt_names.workspace_memory_curator;
                  Prompt_registry.clear_prompt_override Prompt_names.workspace_memory_search;
                  let config = Workspace.default_config base_path in
                  f ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) ~base_path ~config))))))
;;

let user_messages body =
  let messages = Yojson.Safe.from_string body |> member "messages" |> Yojson.Safe.Util.to_list in
  List.filter_map
    (fun msg ->
       match member "role" msg, member "content" msg with
       | `String "user", `String content -> Some content
       | `String "user", `List blocks ->
         List.find_map (fun block ->
           match member "type" block, member "text" block with
           | `String "text", `String content -> Some content
           | _ -> None) blocks
       | _ -> None)
    messages
;;

let user_content body = match user_messages body with
  | first :: _ -> first
  | [] -> fail "expected the user prompt"
;;

(* The JSON input of a classification request. *)
let classification_input user_content =
  let after_heading =
    match String.index_opt user_content '{' with
    | Some idx -> String.sub user_content idx (String.length user_content - idx)
    | None -> user_content
  in
  let trimmed = String.trim after_heading in
  (* strip schema instruction suffix if appended *)
  let line_end = Option.value (String.index_opt trimmed '\n') ~default:(String.length trimmed) in
  Yojson.Safe.from_string (String.sub trimmed 0 line_end)
;;

let classification_response ?(bad = false) ?(shared_claim = false) body =
  if bad then
    `Assoc [ "decisions", `List [] ]
  else
    let json = classification_input (user_content body) in
    let facts_tbl = Hashtbl.create 16 in
    (match member "facts" json with
     | `List items ->
       List.iter
         (fun item ->
            match member "id" item, member "claim" item with
            | `String id, `String claim -> Hashtbl.replace facts_tbl id claim
            | _ -> ())
         items
     | _ -> ());
    let new_fact_ids =
      match member "new_facts" json with
      | `List items ->
        List.filter_map
          (fun item ->
             match member "id" item with
             | `String id -> Some id
             | _ -> None)
          items
      | _ -> []
    in
    let decisions =
      List.map
        (fun id ->
           let claim = Option.value ~default:id (Hashtbl.find_opt facts_tbl id) in
           let kind, value = match new_fact_ids with
             | first :: _ when shared_claim && not (String.equal first id) -> "join_new_claim", first
             | [] | _ :: _ -> "create_claim", claim
           in
           `Assoc [ "fact_id", `String id; "kind", `String kind; "value", `String value ])
        new_fact_ids
    in
    `Assoc [ "decisions", `List decisions ]
;;

(* --- Classification scenes (RFC curator-narrows-a-refused-batch-and-sets-a-
   refused-fact-aside §8.2). Each is judged by the ledger and the requests the
   fake provider received. --- *)

(* The claims a classification request selected. *)
let selected_claims body =
  let json = classification_input (user_content body) in
  let claims =
    match member "facts" json with
    | `List items ->
      List.filter_map
        (fun item ->
           match member "id" item, member "claim" item with
           | `String id, `String claim -> Some (id, claim)
           | _ -> None)
        items
    | _ -> []
  in
  match member "new_facts" json with
  | `List items ->
    List.filter_map
      (fun item ->
         match member "id" item with
         | `String id -> List.assoc_opt id claims
         | _ -> None)
      items
  | _ -> []
;;

let answered body = `OK, F.openai_response (classification_response body)
let bad_request = `Bad_request, {|{"error":{"message":"bad request","type":"invalid_request_error"}}|}
let overloaded = `Service_unavailable, {|{"error":{"message":"overloaded","type":"server_error"}}|}

let too_large =
  ( `Request_entity_too_large
  , {|{"error":{"message":"payload too large","type":"invalid_request_error"}}|} )
;;

let not_json =
  ( `OK
  , {|{"id":"curator-not-json","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":"not json"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
  )
;;

let search_answer probes subjects =
  let row subject =
    `Assoc [ "fact_id", member "id" subject; "per_query", `Int 1;
             "alternatives", `List (List.map (fun text -> `String text) (probes subject)) ]
  in
  `OK, F.openai_response (`Assoc [ "searches", `List (List.rev_map row subjects) ])
;;

(* Keep search visits separate from assignment attempts. Most scenes
   compare membership. A split that checks row order needs the wire order. *)
let scene_server ?(search = search_answer (fun _ -> [])) ?(order = List.sort String.compare)
    ~sw ~net ~clock reply =
  let asked = Atomic.make [] in
  let rec record claims =
    let seen = Atomic.get asked in
    if not (Atomic.compare_and_set asked seen (claims :: seen)) then record claims
  in
  let server =
    F.start_server ~sw ~net ~clock
      (F.Reply_with (fun _ body ->
         match member "subjects" (classification_input (user_content body)) with
         | `List subjects -> search subjects
         | `Null ->
           let claims = order (selected_claims body) in
           record claims;
           reply claims body
         | _ -> fail "unexpected curator request"))
  in
  server, fun () -> List.rev (Atomic.get asked)
;;

let snapshot base_path =
  match Curator.For_testing.snapshot ~base_path with
  | Some snapshot -> snapshot
  | None -> fail "curator owner missing"
;;

let claim_count base_path = List.length (Ledger.claims (get (Ledger.load ~base_path)))
let set_aside base_path = List.length (snapshot base_path).set_aside

let classification_end base_path =
  match (snapshot base_path).classification with
  | None -> "none"
  | Some Curator.Nothing_pending -> "nothing pending"
  | Some (Curator.Not_asked _) -> "not asked"
  | Some Curator.Drained -> "drained"
  | Some (Curator.Withdrawn _) -> "withdrawn"
  | Some Curator.Lane_silent -> "lane silent"
  | Some (Curator.Host_failed (_, detail)) -> "host failed: " ^ detail
;;

(* Start the owner on the facts already committed, wait for its passes to
   end, then run [body]. *)
let run_scene ?(around_start = fun start -> start ()) ~sw ~clock ~base_path ~config body =
  Fun.protect ~finally:(fun () -> Curator.For_testing.stop ~base_path) (fun () ->
    around_start (fun () -> Curator.start ~sw ~config);
    await_owner clock (fun () -> Curator.For_testing.is_idle ~base_path);
    body ())
;;

(* Run [step] and wait for the passes it wakes to end. *)
let after_pass ~clock base_path step =
  Eio.Time.with_timeout_exn clock F.fixture_wait_seconds (fun () ->
    let checkpoint =
      match Curator.For_testing.await_idle ~base_path () with
      | Curator.For_testing.Owner_idle checkpoint -> checkpoint
      | Owner_stopped | Owner_missing -> fail "curator should be idle"
    in
    step ();
    match Curator.For_testing.await_idle ~after:checkpoint ~base_path () with
    | Curator.For_testing.Owner_idle _ -> ()
    | Owner_stopped | Owner_missing -> fail "curator should end the pass")
;;

let tick ~clock base_path =
  after_pass ~clock base_path (fun () -> Curator.retry_pending_observations ~base_path)
;;

let check_withdrawal ?(checks = []) ?(interruptions = []) base_path expected reason =
  match Curator.Status.read ~base_path with
  | Ok (Some status) ->
    let ended = Option.map (fun (pass : Curator.pass) -> pass.outcome) status.last_pass in
    check bool "the old pass was withdrawn by this check" true
      (ended = Some (Curator.Ended (Curator.Withdrawn expected)));
    check bool "the withdrawal still permits a retry" true status.observation_retry;
    let open Yojson.Safe.Util in
    let result = Curator.Status.to_json status |> member "last_pass" |> member "outcome"
                 |> member "classification" in
    check string "the operator sees the same reason" reason (member "reason" result |> to_string);
    let keys = match checks with
      | [] -> ["kind"; "reason"]
      | _ :: _ ->
        check (list string) "only the failed input checks" checks
          (member "input_checks" result |> to_list |> List.map to_string);
        ["input_checks"; "kind"; "reason"]
    in
    let keys = match interruptions with
      | [] -> keys
      | _ :: _ ->
        check (list string) "only the failed retention checks" interruptions
          (member "continuity_checks" result |> to_list |> List.map to_string);
        "continuity_checks" :: keys
    in
    check (list string) "no source or account identity in the reason" keys
      (to_assoc result |> List.map fst |> List.sort String.compare)
  | Ok None | Error _ -> fail "missing last pass during the replacement"
;;

let check_inputs base_path losses checks =
  check_withdrawal ~checks base_path (Curator.Input_committed losses) "input_committed"
;;

let check_interruption base_path why code =
  let losses = Inputs.Continuity_unconfirmed why, [] in
  check_withdrawal ~checks:["continuity"] ~interruptions:[code] base_path
    (Curator.Input_committed losses) "input_committed"
;;

let check_read_failure ~base_path ~inventory =
  match Curator.Status.read ~base_path with
  | Ok (Some { observation_retry; last_pass = Some pass; _ }) ->
    check bool "the tick will retry the failed read" true observation_retry;
    check bool "only this pass supplies the inventory" true (pass.inventory = inventory);
    (match pass.outcome with
     | Ended (Host_failed (step, _)) -> check bool "failed at read time" true (step = Reading)
     | Raised _ | Ended (Nothing_pending | Not_asked _ | Drained | Withdrawn _ | Lane_silent) ->
       fail "expected a failure to read")
  | Ok (Some { last_pass = None; _ } | None) | Error _ -> fail "missing result after read failure"
;;

let operator_status base_path =
  match Curator.Status.read ~base_path with
  | Ok (Some status) -> Curator.Status.to_json status
  | Ok None | Error _ -> fail "missing operator status"
;;

let recorded_coverage base_path =
  operator_status base_path |> member "last_pass" |> member "coverage"
;;

let check_depths expected coverage =
  let open Yojson.Safe.Util in
  let depth row =
    (member "per_query" row |> to_int, member "subjects" row |> to_int, member "with_more" row |> to_int)
  in
  let observed = match member "search_depths" coverage with
    | `Null -> []
    | rows -> List.map depth (to_list rows)
  in
  check (list (triple int int int)) "searched subjects and further matches by limit" expected observed
;;

let check_progress label expected progress =
  let open Yojson.Safe.Util in
  check (pair int int) label expected
    (member "subjects" progress |> to_int, member "confirmed" progress |> to_int)
;;

let last_progress base_path =
  let status = operator_status base_path in
  check bool "finished progress is no longer active" true (member "current_progress" status = `Null);
  status |> member "last_pass" |> member "progress"
;;

let assignment_history base_path = member "assignment_history" (operator_status base_path)

let work_history base_path =
  let status = operator_status base_path in
  let history = member "work_history" status in
  check bool "work and confirmed assignments belong to the same owner" true
    (member "since" history = (member "assignment_history" status |> member "since"));
  history
;;

let work_count history section field =
  member section history |> member field |> Yojson.Safe.Util.to_int
;;

let wait_ms history operation =
  member operation history |> member "wait_ms" |> Yojson.Safe.Util.to_number
;;

let check_walk history operation expected =
  let count = work_count history operation in
  check (triple int int int) (operation ^ " dispatches, grants and stopped waits") expected
    (count "dispatched", count "granted", count "stopped")
;;

let check_outcomes label expected history =
  let open Yojson.Safe.Util in
  let row json =
    let stage = member "stage" json |> to_string_option in
    let allowed = match stage with
      | Some _ -> ["confirmed"; "kind"; "stage"]
      | None -> ["confirmed"; "kind"]
    in
    check (list string) "no source, Keeper, description, reason or group in a count"
      allowed (keys json |> List.sort String.compare);
    member "kind" json |> to_string, stage, member "confirmed" json |> to_int
  in
  let rows = member "outcomes" history |> to_list |> List.map row in
  let sorted = List.sort Stdlib.compare in
  check (list (triple string (option string) int)) label (sorted expected) (sorted rows);
  check int "the reported total is fully accounted for" (member "confirmed" history |> to_int)
    (List.fold_left (fun n (_, _, count) -> n + count) 0 rows)
;;

let check_history label expected history =
  let open Yojson.Safe.Util in
  let count field json = member field json |> to_int in
  let latest = match member "latest" history with
    | `Null -> None
    | item -> Some (count "confirmed" item)
  in
  check (triple int int (option int)) label expected
    (count "confirmed" history, count "batches" history, latest)
;;

let check_search_problems coverage subjects expected =
  let open Yojson.Safe.Util in
  check int "subjects, not failed candidates" subjects (member "original_only" coverage |> to_int);
  let seen = match member "search_problems" coverage with
    | `Null -> []
    | items -> to_list items |> List.map to_string |> List.sort String.compare
  in
  check (list string) "only the distinct outcomes of the failed searches"
    (List.sort String.compare expected) seen
;;

let usage_delta operation metric details =
  let labels = [ "lane", "workspace_memory_curator"; "operation", operation ] @ details in
  let now () = Otel_metric_store.metric_value_or_zero (Keeper_metrics.to_string metric) ~labels () in
  let before = now () in
  fun () -> now () -. before
;;

let refusal_delta operation coverage group =
  usage_delta operation MemoryModelHttpRefusals [ "coverage", coverage; "status_group", group ]
;;

(* One excessive row disqualifies the first slot's entire plan. The next
   finds an old claim with different words. An oversized classification
   then renumbers both subjects without repeating the searches. *)
let test_cross_language_search_before_classification () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let dock = "야간 계류 허용" and light = "등대 수리" in
    let berth = "The harbor permits overnight berthing" and beacon = "Harbor beacon maintenance" in
    (* The last word of a second phrase can cross the shared limit even
       when each phrase fits on its own. Only the accepted plan pairs
       the dock with the berth. *)
    let repeated n =
      String.concat "\u{3000}" (List.init n (fun _ -> "beacon"))
    in
    let all_but_one = repeated (World_memory_search.max_words - 1) in
    let fixtures = [dock, (berth, ["harbor mooring berthing"; "harbor permits"]);
                    light, (beacon, [all_but_one; "beacon"])] in
    let seen = Atomic.make [] and retried = Atomic.make [] in
    let activity () =
      match Curator.Status.read ~base_path with
      | Ok (Some status) -> Curator.Status.to_json status |> member "activity"
      | Ok None | Error _ -> fail "missing curator status during a provider call"
    in
    let visit () = activity () |> member "visit" in
    let check_http expected =
      let stage = activity () |> member "stage" in
      check string "dispatch callback carries a slot" "http"
        Yojson.Safe.Util.(stage |> member "kind" |> to_string);
      check string "the current candidate replaces the last one" expected
        Yojson.Safe.Util.(stage |> member "slot_id" |> to_string)
    in
    let invalid subjects =
      check_http "candidate-0";
      check string "a search does not report an assignment" "search"
        Yojson.Safe.Util.(visit () |> member "kind" |> to_string);
      Atomic.set seen (subjects :: Atomic.get seen);
      search_answer (fun subject ->
        if member "statement" subject = `String dock then ["beacon"]
        else [all_but_one; repeated 2]) subjects
    in
    let search subjects =
      check_http "candidate-1";
      Atomic.set retried (subjects :: Atomic.get retried);
      search_answer (fun subject ->
        let statement = Yojson.Safe.Util.(member "statement" subject |> to_string) in
        snd (List.assoc statement fixtures)) subjects
    in
    let classify claims body =
      let open Yojson.Safe.Util in
      let batch = classification_input (user_content body) in
      match List.filter_map (fun claim -> List.assoc_opt claim fixtures) claims with
      | [] ->
        check_depths [] (visit () |> member "coverage");
        answered body
      | _ :: _ :: _ ->
        check_depths [1, 2, 1] (visit () |> member "coverage");
        too_large
      | [ expected, _ ] ->
        check_depths [1, 1, Bool.to_int (expected = berth)] (visit () |> member "coverage");
        check int "only distinct additional sources count" 1
          (visit () |> member "other_sources" |> to_int);
        let subject = member "new_facts" batch |> to_list |> List.hd in
        let neighbor = match member "neighbors" subject |> to_list with
          | [ id ] -> List.find (fun fact -> member "id" fact = id) (member "facts" batch |> to_list)
          | _ -> fail "the assignment should receive just the matching published source"
        in
        check string "the original source reaches the classifier" expected
          (member "claim" neighbor |> to_string);
        let decision =
          `Assoc [ "fact_id", member "id" subject; "kind", `String "join_claim";
                   "value", member "member_of" neighbor ]
        in
        `OK, F.openai_response (`Assoc [ "decisions", `List [decision] ])
    in
    let first, assignments = scene_server ~search:invalid ~sw ~net ~clock classify in
    let second, _ = scene_server ~search ~sw ~net ~clock classify in
    publish_lane base_path [ first.base_url; second.base_url ];
    commit_facts ~base_path ~keeper_id:"pilot" ~personal:["mooring berthing"] [ berth; beacon ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check bool "no external peer needs a search yet" true (Atomic.get seen = []);
      let reading op outcome metric detail =
        usage_delta op metric [ "transport", "http"; "outcome", outcome; detail ]
      in
      let search_refused = refusal_delta "plan_search" "reported" "other" in
      let classify_refused = refusal_delta "classify" "unreported" "other" in
      let inputs op outcome = reading op outcome MemoryModelTokens ("field", "input") in
      let rejected = inputs "plan_search" "rejected" in
      let accepted = inputs "plan_search" "accepted" in
      let classified = inputs "classify" "accepted" in
      let oversized = reading "classify" "failed" MemoryModelVisits ("coverage", "unreported") in
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"harbor" ~personal:["Private observation"] [ dock; light ]);
      check (float 0.) "a rejected plan still used its input" 1. (rejected ());
      check (float 0.) "the replacement plan counted once" 1. (accepted ());
      check (float 0.) "two failed attempts before narrowing" 2. (oversized ());
      check (float 0.) "a rejected answer is not an HTTP refusal" 0. (search_refused ());
      check (float 0.) "both classifier refusals belong to this operation" 2. (classify_refused ());
      check (float 0.) "both split batches reported separately" 2. (classified ());
      let inputs = Atomic.get seen in
      check bool "the fallback gets the same subjects" true (inputs = Atomic.get retried);
      let subjects = match inputs with
        | [ subjects ] -> subjects
        | _ -> fail "classification split should reuse the accepted plan"
      in
      let open Yojson.Safe.Util in
      check (list string) "the planner only sees new statements"
        (List.sort String.compare [dock; light])
        (List.map (fun item -> member "statement" item |> to_string) subjects |> List.sort String.compare);
      List.iter (fun item ->
        check bool "search carries no file binding or Keeper identity" true
          (member "keeper" item = `Null && member "path" item = `Null)) subjects;
      check (list int) "only the classification was split" [2; 2; 1; 1]
        (List.map List.length (assignments ()));
      check_search_problems (recorded_coverage base_path) 0 [];
      check_depths [1, 2, 1] (recorded_coverage base_path);
      let ledger = get (Ledger.load ~base_path) in
      check int "no invented replacement claims" 2 (List.length (Ledger.claims ledger));
      check_progress "two joins counted once across failed attempts, without new claims"
        (2, 2) (last_progress base_path);
      let history = assignment_history base_path in
      check_history "first publication and both split joins" (4, 3, Some 1) history;
      check int "each split publication gained a supporter on a different claim" 2
        (member "join_support_gains" history |> to_int);
      let work = work_history base_path in
      check int "one combined word overrun, even after the next candidate recovered" 1
        (work_count work "search_rejections" "alternative_words");
      check_walk work "search" (2, 0, 0);
      check_walk work "classify" (5, 0, 0);
      check int "each generation includes failed or rejected visits exactly once"
        (F.post_count first + F.post_count second)
        (work_count work "search" "dispatched" + work_count work "classify" "dispatched");
      check int "splitting the same request did not restore a retired plan" 0
        (member "search_reuses" work |> to_int);
      let membership keeper claim =
        let id = Types.memory_id_of_claim claim in
        let source (fact, _) = match fact with
          | Ledger.Ordinary { keeper_id; claim_sha256 } ->
            String.equal keeper_id keeper && String.equal id (Types.ordinary_memory_id_of_digest claim_sha256)
          | Source_bound _ -> false
        in
        match List.find_opt source (Ledger.dispositions ledger) with
        | Some (_, Ledger.Claim_member id) -> id
        | Some (_, (Conflict_member _ | Excluded _)) | None -> fail "expected a recorded claim"
      in
      List.iter (fun (subject, (old, _)) ->
        check string "each new statement joined its own existing claim"
          (membership "pilot" old) (membership "harbor" subject)) fixtures;
      let report = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
          |> Result.map_error Log_store.error_to_string |> get in
      check int "only the four assignments reached the log" 4 (List.length report.committed_changes)))
;;

let test_search_reset_and_retry () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let searches = Atomic.make 0 and available = Atomic.make false in
    let search subjects =
      if Atomic.fetch_and_add searches 1 = 0 then (
        let key = Prompt_names.workspace_memory_search in
        let prompt = Option.get (Prompt_registry.find_prompt key) in
        (match Prompt_override_write.write ~refresh_curator:Curator.request ~base_path
                 ~revision:prompt.revision key (Some "Search for evidence.\n\n{{workspace_memory_subjects}}") with
         | Ok (Prompt_override_write.Written { curator_refresh = Some Curator.Queued }) -> ()
         | Ok (Written _ | Moved) | Error _ -> fail "saving the search prompt must reset the pass");
        search_answer (fun _ -> ["obsolete"]) subjects)
      else if Atomic.get available then search_answer (fun _ -> []) subjects
      else (
        check_withdrawal base_path Curator.Pass_retired "pass_retired";
        bad_request)
    in
    let evidence = Atomic.make [] in
    let classify _ body =
      let open Yojson.Safe.Util in
      let input = classification_input (user_content body) in
      let row = member "new_facts" input |> to_list |> List.hd in
      Atomic.set evidence ((member "expansion_unavailable" row |> to_bool,
                            member "neighbors" row |> to_list |> List.length) :: Atomic.get evidence);
      answered body
    in
    let server, classified = scene_server ~sw ~net ~clock ~search classify in
    publish_lane base_path [server.base_url];
    commit_facts ~base_path ~keeper_id:"pilot" ["A prior observation"];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"harbor" ["A new observation"]);
      check int "the retired search was replaced" 2 (Atomic.get searches);
      check int "one original lookup after expansion refused" 2 (List.length (classified ()));
      check (pair bool int) "the fallback includes a real old source and says what failed"
        (true, 1) (List.hd (Atomic.get evidence));
      check int "search refusal did not block the new fact" 2 (claim_count base_path);
      check int "the slot never refused this classification" 0 (set_aside base_path);
      check_search_problems (recorded_coverage base_path) 1 ["refused"];
      check_depths [World_memory_search.default_limit, 1, 0] (recorded_coverage base_path);
      check bool "no unnecessary replay" false (snapshot base_path).observation_retry;
      Atomic.set available true;
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"harbor" ["A new observation"; "Another observation"]);
      check int "a fresh plan for the next subject" 3 (Atomic.get searches);
      check (pair bool int) "choosing no alternatives is a successful plan"
        (false, 1) (List.hd (Atomic.get evidence));
      check_search_problems (recorded_coverage base_path) 0 [];
      check int "all facts are available" 3 (claim_count base_path)))
;;

(* Distinct failures can affect the same subject. The middle candidate
   changes its response, then the last recovers. A refusal remains in
   usage even when no subject has to fall back to the original. *)
let test_failed_search_receipts () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let missing _ = `OK, F.openai_response (`Assoc ["searches", `List []]) in
  let response = Atomic.make None and recorded = Atomic.make None in
  let recover = Atomic.make false in
  let last subjects =
    let terms _ =
      if Atomic.get recover then []
      else ["harbor"; String.make World_memory_search.max_query_bytes 'x']
    in
    search_answer terms subjects
  in
  let check_search coverage = function
    | None -> check_search_problems coverage 0 []
    | Some cause -> check_search_problems coverage 1 ["invalid_plan"; cause]
  in
  let reports = Atomic.make [] in
  let pilot = "Harbor depth yesterday" in
  let classify claims body =
    let status = operator_status base_path in
    let coverage = status |> member "activity" |> member "visit" |> member "coverage" in
    let prior = status |> member "last_pass" |> member "coverage" in
    check_search prior (Atomic.get recorded);
    let rows = classification_input (user_content body) |> member "new_facts" |> Yojson.Safe.Util.to_list in
    let unavailable = List.map (fun row ->
      check bool "diagnostic details stay out of model input" true (member "search_problems" row = `Null);
      member "expansion_unavailable" row |> Yojson.Safe.Util.to_bool) rows in
    Atomic.set reports ((claims, coverage, unavailable) :: Atomic.get reports);
    answered body
  in
  let start search =
    let server, _ = scene_server ~sw ~net ~clock ~search (fun claims body ->
      if claims = [pilot] then answered body else classify claims body) in
    server.base_url
  in
  let middle = F.start_server ~sw ~net ~clock (F.Reply_with_receipt (fun _ body ->
    match member "subjects" (classification_input (user_content body)), Atomic.get response with
    | `List _, Some reply -> reply
    | _ -> fail "only a search should reach the middle candidate")) in
  publish_lane ~body_timeouts:["candidate-1", 1.] base_path [start missing; middle.base_url; start last];
  commit_facts ~base_path ~keeper_id:"pilot" [pilot];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
  let facts = ref [] in
  let add expected reply cause limited other =
    let received = refusal_delta "plan_search" "unreported" "429" in
    let rejected = refusal_delta "plan_search" "unreported" "other" in
    Atomic.set response (Some reply);
    facts := expected :: !facts;
    Atomic.set reports [];
    after_pass ~clock base_path (fun () -> commit_facts ~base_path ~keeper_id:"harbor" !facts);
    let current = match Atomic.get reports with
      | [selected, coverage, unavailable] ->
        check (list string) "only the new subject reached the classifier" [expected] selected;
        check (list bool) "only unresolved searches lost expansion" [Option.is_some cause] unavailable;
        coverage
      | [] | _ :: _ :: _ -> fail "expected one classification for the new subject"
    in
    List.iter (fun coverage -> check_search coverage cause) [current; recorded_coverage base_path];
    let attempts = List.length !facts in
    let too_long = if Option.is_some cause then attempts else attempts - 1 in
    let refusals () =
      work_history base_path |> member "search_rejections" |> Yojson.Safe.Util.to_assoc
      |> List.map (fun (name, n) -> name, Yojson.Safe.Util.to_int n) |> List.sort Stdlib.compare
    in
    let before = refusals () in
    check (list (pair string int)) "one diagnosis per rejected plan, even after recovery"
      ["alternative_bytes", too_long; "wrong_count", attempts] before;
    check (list (pair string int)) "another operator read cannot charge the answers again"
      before (refusals ());
    check (float 0.) "HTTP 429s charged to this search" limited (received ());
    check (float 0.) "other HTTP refusals charged to this search" other (rejected ());
    Atomic.set recorded cause
  in
  add "Harbor depth today"
    (F.Complete_response (`Internal_server_error, {|{"error":{"message":"429","type":"server_error"}}|}))
    (Some "busy") 0. 1.;
  add "Harbor depth tomorrow"
    (F.Complete_response (`Too_many_requests, {|{"error":{"message":"usage exhausted","code":"1308"}}|}))
    (Some "http_429") 1. 0.;
  add "Harbor depth at high tide"
    (F.Complete_response (`OK, {|{"error":{"code":429,"message":"rate limited"}}|}))
    (Some "busy") 0. 0.;
  add "Harbor depth at low tide" (F.Refusal_without_body `Too_many_requests) (Some "http_429") 1. 0.;
  Atomic.set recover true;
  add "Harbor depth at midday"
    (F.Complete_response (`Too_many_requests, {|{"error":{"message":"rate limited"}}|}))
    None 1. 0.;
  check int "reading diagnostics never dispatches another search" (List.length !facts) (F.post_count middle);
  check int "each new subject is recorded once" (1 + List.length !facts) (claim_count base_path)
;;

let with_readers base_path f =
  Rbac.with_fixture ~base_path ~operator_keepers:["pilot"; "harbor"] @@ fun people ->
  let person = "worker-keeper" and keeper_id = "keeper-w" in
  Rbac.create_person_keeper people ~owner:people.worker_user_id ~keeper_id ~engine_name:person;
  let set readers =
    let id = Authz_types.Keeper_id.of_string keeper_id |> Result.get_ok in
    match Authz_keeper.set_readers people.zone ~user_id:people.worker_user_id ~keeper_id:id readers with
    | Ok () -> ()
    | Error e -> fail (Authz_keeper.error_detail e)
  in
  f people person set
;;

let test_operator_scope_for_both_steps () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
    with_readers base_path @@ fun people person set ->
      let private_claim = "Private berth" and published = "Berth at the pier" in
      let first = "계류장" and later = "정박지" in
      let searches = Atomic.make [] and requests = Atomic.make [] and revoke = Atomic.make true in
      let search subjects =
        let claims = List.map (fun row -> Yojson.Safe.Util.(member "statement" row |> to_string)) subjects in
        Atomic.set searches (claims :: Atomic.get searches);
        if List.mem private_claim claims && Atomic.exchange revoke false then
          set Authz_keeper_event.Owner_only;
        search_answer (fun _ -> ["berth"]) subjects
      in
      let classify selected body =
        let open Yojson.Safe.Util in
        let input = classification_input (user_content body) in
        let facts = member "facts" input |> to_list in
        let texts = List.map (fun f -> member "claim" f |> to_string) facts in
        Atomic.set requests (texts :: Atomic.get requests);
        if selected = [private_claim] then (
          let subject = member "new_facts" input |> to_list |> List.hd in
          let pilot = List.find (fun row -> member "keeper" row = `String "pilot") facts in
          let decision = `Assoc ["fact_id", member "id" subject; "kind", `String "join_claim";
                                 "value", member "member_of" pilot] in
          `OK, F.openai_response (`Assoc ["decisions", `List [decision]]))
        else answered body
      in
      let server, assigned = scene_server ~sw ~net ~clock ~search classify in
      publish_lane base_path [server.base_url];
      commit_facts ~base_path ~keeper_id:"pilot" [published];
      commit_facts ~base_path ~keeper_id:person [private_claim];
      commit_facts ~base_path ~keeper_id:"unregistered" ["berth"];
      run_scene ~sw ~clock ~base_path ~config @@ fun () ->
        check bool "no other readable source means no search" true (Atomic.get searches = []);
        check (list (list string)) "only operator-readable subjects" [[published]] (assigned ());
        check_progress "only the operator's readable subject counts" (1, 1) (last_progress base_path);
        after_pass ~clock base_path (fun () ->
          commit_facts ~base_path ~keeper_id:"harbor" [first]);
        check (list (list string)) "the planner receives no private subjects" [[first]] (Atomic.get searches);
        check (list string) "a stronger private hit cannot displace the public one"
          [first; published] (List.hd (Atomic.get requests));
        after_pass ~clock base_path (fun () -> set Authz_keeper_event.Shared_pool);
        check bool "revoked during the lookup" false (Atomic.get revoke);
        check int "revocation allows neither classification nor original-only fallback" 2
          (List.length (assigned ()));
        after_pass ~clock base_path (fun () -> set Authz_keeper_event.Shared_pool);
        check (list string) "a grant needs no new Keeper write" [private_claim] (List.hd (List.rev (assigned ())));
        after_pass ~clock base_path (fun () -> set Authz_keeper_event.Owner_only);
        after_pass ~clock base_path (fun () ->
          commit_facts ~base_path ~keeper_id:"harbor" [first; later]);
        check (list string) "a hidden contributor withholds the entire prior group" [later]
          (List.hd (Atomic.get requests));
        let ledger = get (Ledger.load ~base_path) in
        check int "the reader projection never replaces the full ledger" 4
          (List.length (Ledger.dispositions ledger));
        after_pass ~clock base_path (fun () ->
          Rbac.register_operator_keeper people "unregistered");
        check (list string) "operator registration wakes the previously unreadable source"
          ["berth"] (List.hd (List.rev (assigned ())))
;;

(* The current read alone cannot attest to a Keeper who left the
   inventory between the classification and its replacement. *)
let test_recheck_absent_reader () =
  with_fixture @@ fun ~sw:_ ~net:_ ~clock:_ ~base_path ~config:_ ->
  with_readers base_path @@ fun _ person set ->
  let module Operator = Workspace_memory_operator in
  let module Search = Workspace_memory_search_plan in
  let capture () =
    let read = get (Workspace_memory_context.collect ~base_path) in
    let raw = Ledger.reconcile Ledger.empty (Workspace_memory_context.keepers read) in
    let scope, visible = get (Operator.capture raw) in
    scope, visible.new_facts
  in
  set Authz_keeper_event.Shared_pool;
  commit_facts ~base_path ~keeper_id:"pilot" ["A shared question"];
  commit_facts ~base_path ~keeper_id:person ["A former source"];
  let previous, before = capture () in
  commit_facts ~base_path ~keeper_id:person [];
  let current, after = capture () in
  check (pair int int) "one source left" (2, 1) (List.length before, List.length after);
  let subject = match after with [only] -> only | _ -> fail "expected one remaining subject" in
  let id = "f1" in
  let row = `Assoc [ "fact_id", `String id; "per_query", `Int 1;
                     "alternatives", `List [`String "shared"] ] in
  let plan = get (Search.decode ~selected:[id, subject] (`Assoc ["searches", `List [row]])) in
  let reuse = Operator.keep_revalidated_search ~previous ~current in
  check bool "the earlier scope still permits these search terms" true
    (Option.equal (Ledger.Fact_map.equal ( = )) (Some plan) (get (reuse (Some plan))));
  set Authz_keeper_event.Owner_only;
  check bool "the current scope still stands" true
    (get (Operator.confirm current) = Operator.Unchanged);
  check bool "the earlier decision changed, no terms reach retrieval" true
    (Option.is_none (get (reuse (Some plan))));
  Rbac.with_unreadable_zone (fun () ->
    check bool "unavailable authority is an error, never a fallback" true
      (Result.is_error (reuse (Some plan)));
    check bool "a miss needs no old authority read" true (Option.is_none (get (reuse None))))
;;

(* No client seat is returned until both the withdrawal and the replacement
   have finished. A flag checked only before dispatch cannot pass this. *)
let test_withdraw_waiting_requests () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  F.with_official_client_runtimes @@ fun () ->
  with_readers base_path @@ fun _ person set ->
  let module Scheduler = Llm_provider.Slot_scheduler in
  let runtime_id = F.cli_primary_runtime in
  let runtime = Option.get (Runtime.get_runtime_by_id runtime_id) in
  let client = Exact_lane_slots.Cli_slot { runtime_id; runtime = Some runtime } in
  check (option int) "the registered client handles its own output reservation"
    (Some (Runtime_instance.max_context_of_runtime runtime))
    (Option.map Llm_provider.Input_budget.to_int (Exact_lane_slots.input_budget client));
  let seats =
    match Exact_lane_slots.account_scheduler runtime with
    | Some seats -> seats
    | None -> fail "missing client account"
  in
  let server, assigned = scene_server ~sw ~net ~clock (fun _ -> answered) in
  let busy_lane () =
    let catalog = F.resolver_snapshot ~source:base_path [{ F.id = "fixture"; base_url = server.base_url }] in
    ignore (F.publish_registry ~lane_id:curator_lane_id ~official_clients:[runtime_id] ~slot_ids:[] catalog)
  in
  let free_lane () = publish_lane base_path [server.base_url] in
  let queue () = (Scheduler.snapshot seats).queue_length in
  let blocked ?facts:expected visit =
    await_owner clock (fun () ->
      match Curator.Status.read ~base_path with
      | Ok (Some ({ activity = Curator.Walking_lane { stage; visit = active; facts; _ }; _ } as state)) ->
        let waiting = match stage with
          | Waiting_for_slot _ -> true
          | Choosing_slot | Measuring_input _ | Dispatching_http _ | Running_client _ -> false
        in
        if not waiting || active <> visit || queue () = 0
           || Option.exists (( <> ) facts) expected then false else
        let open Yojson.Safe.Util in
        let stage = Curator.Status.to_json state |> member "activity" |> member "stage" in
        let start = member "at_start" stage in
        (match member "queues" start |> to_list with
         | [group] ->
           check (list string) "only this client was waiting"
             [runtime_id] (member "slot_ids" group |> to_list |> List.map to_string);
           let capacity = (Scheduler.snapshot seats).max_slots in
           check (triple int int int) "usage was captured before the Curator joined"
             (capacity, capacity, 0)
             (member "active" group |> to_int, member "max_slots" group |> to_int,
              member "already_waiting" group |> to_int);
           check int "the Curator has now joined" 1 (queue ());
           check string "the actual admission class" "background"
             (member "queue_class" group |> to_string);
           check int "no earlier background traffic" 0 (member "same_class" group |> to_int);
           check bool "the client uses strict priority" true
             (List.assoc "priority_run_limit" (to_assoc group) = `Null);
           true
         | _ -> fail "expected one queue for the busy client")
      | Ok (Some { activity = (Waiting | Reading_stores _ | Preparing_request _
                              | Recording_answer _); _ })
      | Ok None | Error _ -> false)
  in
  let acquired = ref 0 in
  Fun.protect ~finally:(fun () -> for _ = 1 to !acquired do Scheduler.release seats done) @@ fun () ->
  for _ = 1 to (Scheduler.snapshot seats).max_slots do
    check bool "client seat held by another caller" true (Scheduler.try_acquire seats);
    incr acquired
  done;
  set Authz_keeper_event.Shared_pool;
  busy_lane ();
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    after_pass ~clock base_path (fun () ->
      commit_facts ~base_path ~keeper_id:"pilot" ["withdraw this fact"];
      blocked (Curator.Classifying { other_sources = 0;
        coverage = { original_only = 0; omitted_neighbors = 0;
                     search_depths = Curator.Search_depths.empty;
                     search_problems = Workspace_memory_search_plan.Problems.empty } });
      check_walk (work_history base_path) "classify" (0, 0, 0);
      commit_facts ~base_path ~keeper_id:"pilot" []);
    check int "removing a subject leaves the queue" 0 (queue ());
    check int "no claim for a withdrawn fact" 0 (claim_count base_path);
    let stopped = work_history base_path in
    check_walk stopped "classify" (0, 0, 1);
    check int "one retired pass despite its subsequent empty read" 1
      (work_count stopped "withdrawals" "input_committed");
    check bool "the real wait for the busy client was timed" true (wait_ms stopped "classify" > 0.);
    check bool "refresh cannot recount an ended wait" true (stopped = work_history base_path);
    after_pass ~clock base_path free_lane;
    after_pass ~clock base_path (fun () -> commit_facts ~base_path ~keeper_id:"pilot" ["published"]);
    after_pass ~clock base_path busy_lane;
    after_pass ~clock base_path (fun () ->
      commit_facts ~base_path ~keeper_id:person ["private again"];
      blocked Curator.Choosing_queries;
      set Authz_keeper_event.Owner_only);
    check int "revoking access releases the wait without another memory write" 0 (queue ());
    check int "the revoked source did not get a fallback assignment" 1 (claim_count base_path);
    commit_facts ~base_path ~keeper_id:"harbor" ["new fact"];
    blocked Curator.Choosing_queries;
    (* This changes only who may read the already committed source.
       Neither request can acquire a seat. The replacement's subjects
       tell us which of the two scopes is now being used. *)
    set Authz_keeper_event.Shared_pool;
    blocked ~facts:2 Curator.Choosing_queries;
    check_withdrawal base_path Curator.Read_scope_changed "read_scope_changed";
    set Authz_keeper_event.Owner_only;
    blocked ~facts:1 Curator.Choosing_queries;
    check_withdrawal base_path Curator.Read_scope_changed "read_scope_changed";
    Rbac.with_unreadable_zone (fun () ->
      await_owner clock (fun () -> Curator.For_testing.is_idle ~base_path);
      check int "a stopped authority cancels the wait with every seat still held" 0 (queue ());
      check int "no assignment when authority cannot be checked" 1 (claim_count base_path);
      check_read_failure ~base_path ~inventory:Curator.Collected);
    after_pass ~clock base_path (fun () ->
      Curator.retry_pending_observations ~base_path;
      blocked Curator.Choosing_queries;
      free_lane ());
    check int "replacing the lane releases the search wait" 0 (queue ());
    let work = work_history base_path in
    check_walk work "classify" (2, 0, 1);
    check_walk work "search" (1, 0, 5);
    check int "three authority changes retired a pass each" 3
      (work_count work "withdrawals" "read_scope_changed");
    check int "authority read failure stopped the wait without a lane change" 1
      (work_count work "withdrawals" "lane_changed");
    check (list (list string)) "only fresh classifications" [["published"]; ["new fact"]] (assigned ());
    check int "the replacement planned the lookup before classifying" 3 (F.post_count server);
    check int "no lost fact and no duplicate" 2 (claim_count base_path)
;;

let test_search_lane_replaced () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let fresh_search subjects =
      check_withdrawal base_path Curator.Lane_changed "lane_changed";
      search_answer (fun _ -> []) subjects
    in
    let replacement, assigned = scene_server ~sw ~net ~clock ~search:fresh_search (fun _ -> answered) in
    let search subjects =
      publish_lane base_path [replacement.base_url];
      search_answer (fun _ -> []) subjects
    in
    let original, before = scene_server ~sw ~net ~clock ~search (fun _ -> answered) in
    publish_lane base_path [original.base_url];
    commit_facts ~base_path ~keeper_id:"alpha" ["prior"];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"beta" ["pending"]);
      check (list (list string)) "a retired slot gets no classification" [["prior"]] (before ());
      check (list (list string)) "the new lane starts with a fresh plan" [["pending"]] (assigned ());
      check int "the new slot handled both requests" 2 (F.post_count replacement);
      check int "one decision for each subject" 2 (claim_count base_path)))
;;

let commit_file ~base_path ~config ~keeper_id now claim =
  let module Source = Keeper_memory_source_current in
  let meta = get (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String keeper_id; "trace_id", `String "curator-source"])) in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let source_path = "guide.txt" in
  Fs_compat.mkdir_p root;
  Fs_compat.save_file (Filename.concat root source_path) claim;
  let ordinary_facts ~keepers_dir =
    Result.map (function None -> [] | Some (snapshot : Current.t) -> snapshot.facts)
      (Current.read_for_keepers_dir ~keepers_dir ~keeper_id)
  in
  Source.upsert_file_fact ~ordinary_facts ~config ~meta ~keepers_dir ~now ~claim ~source_path ()
  |> Result.map_error Source.write_error_to_string |> get |> ignore
;;

let test_search_loses_its_subject store () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let module Commits = Keeper_memory_commit_notifications in
    let keeper_id = "archivist" in
    let save now claim =
      match store with
      | Commits.Ordinary -> commit_facts ~base_path ~keeper_id [claim]
      | Source_bound -> commit_file ~base_path ~config ~keeper_id now claim
    in
    let changed = Atomic.make false in
    let search subjects =
      if not (Atomic.exchange changed true) then save 2. "replacement"
      else (match store with
        | Ordinary -> check_interruption base_path Notice_without_proof "notice_without_proof"
        | Source_bound -> check_inputs base_path (Inputs.Source_bound_committed, []) ["source_bound"]);
      search_answer (fun _ -> []) subjects
    in
    let server, classified = scene_server ~sw ~net ~clock ~search (fun _ -> answered) in
    publish_lane base_path [server.base_url];
    commit_facts ~base_path ~keeper_id:"author" ["original"];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      after_pass ~clock base_path (fun () -> save 1. "withdrawn");
      check bool "the first source reached search" true (Atomic.get changed);
      check (list (list string)) "only the current subject reaches classification"
        [["original"]; ["replacement"]] (classified ());
      let report = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
          |> Result.map_error Log_store.error_to_string |> get in
      check int "the obsolete plan never caused an intermediate write" 2
        (List.length report.committed_changes)))
;;

let seed_peer ~base_path claim =
  let fact = Ledger.Ordinary { keeper_id = "peer"; claim_sha256 = Agent_core_sha256.hex claim } in
  commit_facts ~base_path ~keeper_id:"peer" [claim];
  let ledger = Ledger.apply Ledger.empty ~selected:[{ fact; claim }]
      [{ fact; decision = Create_claim claim }] |> Result.map_error Ledger.apply_error_to_string |> get in
  get (Ledger.save ~base_path ledger)
;;

(* All first_seen values coincide, so the new alpha fact sorts before
   the surviving zulu fact. Search can still select it as a neighbour. *)
let test_replaced_subject phase () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let stable = "prism" and first = "copper" and second = "amber" and last = "silver" in
  let replace claim = commit_facts ~base_path ~keeper_id:"alpha" [claim] in
  let peer = "anchor" in
  seed_peer ~base_path peer;
  replace first;
  commit_facts ~base_path ~keeper_id:"zulu" [stable];
  let searches = ref [] in
  let search subjects =
    let statements = List.map Yojson.Safe.Util.(fun row -> member "statement" row |> to_string) subjects in
    let previous = !searches in
    searches := statements :: previous;
    let probes =
      match previous with
      | [] ->
        (match phase with
         | `Search | `Neighbor -> replace second
         | `Same_subject -> replace first
         | `Classification -> ());
        [peer]
      | [_] ->
        check_interruption base_path Notice_without_proof "notice_without_proof";
        (match phase with
         | `Search -> replace last; [peer]
         | `Classification | `Same_subject -> [peer]
         | `Neighbor -> [second])
      | _ -> [peer]
    in
    search_answer (fun _ -> probes) subjects
  in
  let classify claims body =
    if phase = `Classification && List.mem first claims then replace second;
    if phase = `Neighbor && claims = [stable] then (
      let input = classification_input (user_content body) in
      let sources = Yojson.Safe.Util.(member "facts" input |> to_list |> filter_member "claim" |> filter_string) in
      check bool "the new source is eligible as ranked evidence" true (List.mem second sources);
      replace last);
    answered body
  in
  let server, classified = scene_server ~search ~sw ~net ~clock classify in
  publish_lane base_path [server.base_url];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    let next, assignments = match phase with
      | `Search -> [last], [[stable]; [last]]
      | `Same_subject -> [first], [[stable]; [first]]
      | `Classification -> [second], [[first; stable]; [stable]; [second]]
      | `Neighbor -> [last; stable], [[stable]; [stable; last]]
    in
    check (list (list string)) "re-read survivors before admitting replacement subjects"
      [[first; stable]; [stable]; next] (List.rev !searches);
    check (list (list string)) "a newer revision only interrupts a request that uses it"
      assignments (classified ());
    let final = match phase with
      | `Classification -> second
      | `Same_subject -> first
      | `Search | `Neighbor -> last in
    let claims = Ledger.claims (get (Ledger.load ~base_path)) |> List.map snd in
    check (list string) "only current claims" (List.sort String.compare [peer; stable; final])
      (List.sort String.compare claims);
    let report = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
        |> Result.map_error Log_store.error_to_string |> get in
    check int "no withdrawn decision was ever published" 2 (List.length report.committed_changes)
;;

(* Hold the only HTTP seat until the owner really joins this provider's
   queue. A new pass would send a different first search after release. *)
let start_queued ~clock ~base_url ~while_waiting start =
  let module Exact = Agent_core.Exact_output in
  let module Admission = Llm_provider.Provider_admission in
  (* Embedded targets need a registered provider and a model declaration.
     The binding supplies the loopback address and its own synthetic key. *)
  let capabilities =
    { Llm_provider.Capabilities.default_capabilities with
      supports_response_format_json = true
    ; supports_structured_output = true
    ; max_context_tokens = Some 65_536
    ; max_output_tokens = Some F.fixture_max_output_tokens
    }
  in
  let binding = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"openai" ~model_id:"curator-fixture"
      ~base_url ~api_key:"fixture-only" ~request_path:"/v1/chat/completions"
      ~model_capabilities_override:capabilities
      ~max_concurrent_requests:1 ~connect_timeout_s:F.fixture_post_connect_timeout_seconds ()
  in
  let target : Exact.declared_target =
    { target_ref = "fixture.queued"; binding; credential = Credential_resolved binding.api_key
    ; body_timeout_s = Some F.fixture_post_body_timeout_seconds; model_declaration = Declared_model capabilities }
  in
  let catalog =
    Exact.load_resolver_snapshot ~catalog:(Exact.Embedded_with_targets [target]) ()
    |> Result.map_error Runtime_exact_output_registry.resolver_snapshot_error_to_string |> get
  in
  ignore (F.publish_registry ~lane_id:curator_lane_id ~slot_ids:[target.target_ref] catalog);
  Admission.with_admission ~config:binding (fun () ->
    start ();
    await_owner clock (fun () ->
      match Admission.snapshot_for ~config:binding with
      | Some usage -> usage.queue_length = 1
      | None -> false);
    while_waiting ())
;;

(* The writer answers its caller before publishing its wake. Return a
   model response only after the announced line is visible between events.
   This exercises the actual journal, snapshot and subscriber together. *)
let settled_writer ~sw ~clock ~base_path ~config keeper_id =
  Masc_test_deps.ensure_memory_writer ~sw ~config keeper_id;
  let table = Option.get (Keeper_memory_writers.find ~base_path) in
  fun action ->
    match Librarian_writers.write table keeper_id ~by:Keeper ~trace:"writer-step" action with
    | Written c ->
      await_owner clock (fun () ->
        match Librarian_writers.observe table keeper_id with
        | Published (_, Committed last) -> c.revision = last.revision
        | Published (_, Started _) | Unchecked _ -> false);
      c
    | Recovery_required _ | Already_held | Already_done | Already_absent
    | Refused _ | Not_a_snapshot _ | Unavailable _ -> fail "expected a durable memory change"
;;

(* Exercise the real writer, journal compaction, subscriber and admission
   guard. The curator asks about one fact while a molt removes either
   that fact or a different one in the same writer's store. *)
let test_molt_during_classification ~remove_subject () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let keeper_id = "harbor" and subject = "Harbor tide" and spare = "Old route" in
  let remove = if remove_subject then subject else spare in
  let module Writers = Librarian_writers in
  let module Commits = Keeper_memory_commit_notifications in
  let slot = "fixture.cleanup" in
  let ask_room (input : Librarian_ask.room_input) : Librarian_room_result.t =
    let line = Option.get (input.tail ()) in
    let id = Option.get (Librarian_question_id.of_halves
        ~front:(String.make 32 '1') ~back:(String.make 32 '2')) in
    let question : Librarian_room_result.question =
      { id; memory = ["retire", Types.memory_id_of_claim remove]; shared = []
      ; shown_memory = None; basis = Librarian_log.snapshot_after line; trace = input.asked.trace }
    in
    let answer : Librarian_answer.t =
      { question = id; working_state = Keep; ops = [Molt { refs = ["retire"]; reason = "archived" }] }
    in
    Room_answered { question; answer; slot }
  in
  let writers = Keeper_memory_writers.start ~sw ~config ~ask:Masc_test_deps.never_asks
      ~ask_room ~start_turn_log:(Keeper_turn_log_store_start.run config) in
  let declaration : Librarian_machine.declared =
    let target : Librarian_memory_lane.target =
      Cli { runtime_id = slot; api_name = slot; binding = Agent_core.Checkpoint_objects.digest_of_bytes slot }
    in
    let schema = `Assoc ["type", `String "object"] in
    { value =
        { question = { prompt = "cleanup"; answer_schemas = { range = schema; item_alone = schema; room = schema }
                     ; max_output_tokens = F.fixture_max_output_tokens }
        ; slots = [{ id = slot; target; window = 200_000 }]; unadmitted = [] }
    ; resolved = { slots = [] } }
  in
  Writers.declaration_changed writers (Some declaration);
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let add claim = write (Remember { claim; category = Types.Fact; basis = Observed Transcript }) in
  ignore (add spare);
  let start = add subject in
  let fact claim = Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim } in
  let prior = Ledger.apply Ledger.empty ~selected:[{ fact = fact spare; claim = spare }]
      [{ fact = fact spare; decision = Create_claim spare }]
      |> Result.map_error Ledger.apply_error_to_string |> get in
  get (Ledger.save ~base_path prior);
  let notices = Atomic.make [] in
  let unsubscribe = Commits.subscribe_with_rewrites (fun event proof ->
    if String.equal event.keeper_id keeper_id then Atomic.set notices (proof :: Atomic.get notices)) in
  Eio.Switch.on_release sw unsubscribe;
  let classify _ body =
    if Atomic.get notices = [] then (
      Writers.compaction_epoch_advanced writers keeper_id ~epoch_id:1;
      await_owner clock (fun () ->
        match Writers.observe writers keeper_id with
        | Published (_, Committed { cause = Checkpoint _; _ }) -> true
        | Published (_, (Started _ | Committed _)) | Unchecked _ -> false));
    answered body
  in
  let server, asked = scene_server ~sw ~net ~clock classify in
  publish_lane base_path [server.base_url];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    let checkpoint = match Writers.observe writers keeper_id with
      | Published (_, Committed ({ cause = Checkpoint _; _ } as row)) -> row
      | Published (_, (Started _ | Committed _)) | Unchecked _ -> fail "expected the installed checkpoint" in
    (match Atomic.get notices with
     | [Some proof] ->
       check bool "the notice spans the actual installation" true
         (proof.before = (start.revision, start.after)
          && proof.after = (checkpoint.revision, checkpoint.after));
       check (list string) "the checkpoint did not hide the removal"
         [Types.memory_id_of_claim remove] proof.affected
     | _ -> fail "expected exactly one attested rewrite");
    check (list (list string)) "no repeated model call for an unrelated change" [[subject]] (asked ());
    let final = get (Ledger.load ~base_path) in
    check bool "only a still-retained subject may commit" (not remove_subject)
      (Option.is_some (Ledger.disposition final (fact subject)));
    let work = work_history base_path in
    check_walk work "classify" (1, 0, 0);
    check bool "immediate compaction leaves the continuity proof intact" true
      (member "continuity_checks" work = `Assoc []);
    if remove_subject then (
      check int "one superseded pass" 1 (work_count work "withdrawals" "input_committed");
      check int "the actual subject left" 1 (work_count work "input_checks" "subject"))
    else check bool "no retirement for an unrelated row" true (member "withdrawals" work = `Assoc [])
;;

(* The same writer stream can straddle a Keeper read at different
   boundaries. Capture actual journals, projections and requests and
   vary when the owner installs the read without racing a scheduler. *)
let test_collection_overlap () =
  with_fixture @@ fun ~sw ~net:_ ~clock ~base_path ~config ->
  let module Context = Workspace_memory_context in
  let module Request = Workspace_memory_request in
  let module Commits = Keeper_memory_commit_notifications in
  let keeper_id = "ferry" in
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let add claim = write (Remember { claim; category = Types.Fact; basis = Observed Transcript }) in
  let capture () =
    let context = get (Context.collect ~base_path) in
    let _, read = Ledger.reconcile Ledger.empty (Context.keepers context)
                  |> Workspace_memory_operator.capture |> get in
    let bases = Context.ordinary_bases context in
    let batch =
      match Request.prepare ~search:Request.Selected_only ~render:(fun json -> Ok (Yojson.Safe.to_string json))
              ~ledger:read.ledger ~current:read.current_facts ~previous_claims:(Ledger.previous_claim_ids read)
              ~pending:read.new_facts ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0) with
      | Ok (Some batch) -> batch
      | Ok None | Error _ -> fail "expected a readable request"
    in
    let required = Inputs.required ~ledger:read.ledger batch in
    fun ?(bases = bases) during_read ->
      let installed = Inputs.install ~during_read (Inputs.capture ~bases read) in
      Inputs.losses installed required
  in
  ignore (add "river crossing");
  let first = capture () in
  let seen = Atomic.make Inputs.empty in
  let collect event proof = Atomic.set seen (Inputs.observe event proof (Atomic.get seen)) in
  let unsubscribe = Commits.subscribe_with_rewrites (fun event proof ->
      if event.keeper_id = keeper_id then collect event proof) in
  Fun.protect ~finally:unsubscribe @@ fun () ->
  let route = "island landing" in
  let landing = add route in
  let middle = capture () in
  let prefix = Atomic.get seen in
  let upper = add "upper deck" in
  let uninterrupted = Atomic.get seen in
  check bool "a read may precede every unrelated addition" true (first uninterrupted = None);
  check bool "an addition already in the read cannot withdraw its own row" true
    (middle uninterrupted = None);
  let unconfirmed why = Some (Inputs.Continuity_unconfirmed why, []) in
  check bool "notices on their own cannot attest to an unchecked read" true
    (middle ~bases:Set_util.StringMap.empty uninterrupted = unconfirmed Read_unverified);
  (* The basis comes from the actual read. Cross two images in the
     notice, where we can simulate a faulty publisher independently. *)
  let keepers_dir = Unix.realpath (Config_dir_resolver.keepers_dir_for_base_path ~base_path) in
  Atomic.set seen Inputs.empty;
  notify_rewrite ~keepers_dir ~keeper_id ~effects:landing.effects
    ~before:(landing.revision - 1, landing.basis) ~after:(landing.revision, upper.after);
  check bool "a revision cannot be matched to another image in the chain" true
    (middle (Atomic.get seen) = unconfirmed Read_outside_chain);
  Atomic.set seen uninterrupted;
  ignore (write (Retract { id = Types.memory_id_of_claim route; reason = "change of route" }));
  let restored = add route in
  let final = capture () in
  let history = Atomic.get seen in
  check bool "a later return cannot restore an interrupted subject" true
    (middle history = Some (Inputs.Subject_affected, []));
  check bool "the inventory can include every announced line" true (final history = None);
  check bool "a different revision lies outside the announced interval" true
    (final prefix = unconfirmed Read_outside_chain);
  Commits.notify_committed { keepers_dir; keeper_id; store = Ordinary; revision = restored.revision };
  check bool "a bare recovery at the same revision still breaks the read" true
    (final (Atomic.get seen) = unconfirmed Notice_without_proof);
  Atomic.set seen prefix;
  ignore (add "wharf");
  let current = capture () in
  check bool "missing transitions break even a matching final image" true
    (current (Atomic.get seen) = unconfirmed Disconnected_notices);
  Commits.notify_committed { keepers_dir; keeper_id; store = Ordinary; revision = restored.revision };
  check bool "a later recovery does not change why the read broke" true
    (current (Atomic.get seen) = unconfirmed Disconnected_notices);
  (* Two more stores lack a proof. Both fail the same check, independent
     of the ferry's earlier gap. All three stores belong to one read. *)
  let stores = ["port"; "starboard"] in
  List.iter (fun keeper_id -> commit_facts ~base_path ~keeper_id [keeper_id]) stores;
  let combined = capture () in
  let arrival read keeper_id =
    Inputs.observe { keepers_dir; keeper_id; store = Ordinary; revision = 1 } None read
  in
  check bool "one interruption of each kind survives across stores" true
    (combined (List.fold_left arrival (Atomic.get seen) stores)
     = Some (Inputs.Continuity_unconfirmed Notice_without_proof,
             [Inputs.Continuity_unconfirmed Disconnected_notices]))
;;

(* Start the writer from a real checkpoint. A damaged earlier row is
   carried in the archive while the live suffix and snapshot agree. *)
let checkpoint_with_unreadable_entry ~base_path ~config keeper_id =
  let turns_dir = Workspace.keepers_runtime_dir config in
  let memory_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Masc_test_deps.start_turn_log ~keepers_dir:turns_dir ~keeper_name:keeper_id
    ~trace_id:("trace-" ^ keeper_id) ~closed_messages:0;
  let at = 1_700_000_010. in
  let store = match Librarian_store.boot ~memory_dir ~turns_dir ~keeper_id ~at with
    | Ok store -> store
    | Error _ -> fail "could not open the initial journal"
  in
  let path = Librarian_log_store.archive_path_for_keepers_dir ~keepers_dir:memory_dir ~keeper_id in
  get (Fs_compat.save_file_atomic_strict path "damaged\n");
  match Librarian_store.compact_log store ~at with
  | Ok _ -> ()
  | Error _ -> fail "the checkpoint did not retain the damaged row"
;;

let test_partial_history_basis () =
  with_fixture @@ fun ~sw ~net:_ ~clock ~base_path ~config ->
  let module Context = Workspace_memory_context in
  let keeper_id = "port" in
  checkpoint_with_unreadable_entry ~base_path ~config keeper_id;
  let observe label ~sequence_gap ~attested =
    let context = get (Context.collect ~base_path) in
    let keeper = List.find (fun (k : Context.keeper) -> k.keeper_id = keeper_id)
        (Context.keepers context) in
    (match keeper.ordinary, keeper.departures with
     | Available _, Unavailable gap ->
       check bool "history remains incomplete with the expected suffix" true
         (gap.reason = History_unreadable_entries
          && gap.also = (if sequence_gap then [History_sequence_unconfirmed] else []))
     | (Missing | Unavailable _), _ | Available _, (Available _ | Missing) ->
       fail "expected a readable snapshot and unavailable departures");
    check bool label attested (Set_util.StringMap.mem keeper_id (Context.ordinary_bases context))
  in
  observe "an unopened writer cannot attest to a read" ~sequence_gap:false ~attested:false;
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let add claim =
    ignore (write (Remember { claim; category = Types.Fact; basis = Observed Transcript }))
  in
  add "Pier";
  add "Ferry";
  observe "the writer and suffix agree" ~sequence_gap:false ~attested:true;
  (* Damage the middle commit in this fixture without moving or changing
     the published tail. Its writer check alone would still succeed. *)
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let bytes = Bytes.of_string (Fs_compat.load_file path) in
  let first = Bytes.index bytes '\n' + 1 in
  let ending = Bytes.index_from bytes first '\n' in
  Bytes.fill bytes first (ending - first) '?';
  get (Fs_compat.save_file_atomic_strict path (Bytes.to_string bytes));
  observe "the same tail cannot cover a missing commit" ~sequence_gap:true ~attested:false
;;

let test_ordinary_commits ?(archive_gap = false) scenario () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
    let keeper_id = "harbor" in
    let initial = "Harbor entrance" and fresh = "Harbor hours" and later = "Harbor tide" in
    let queued = "Harbor map" and peer = "Harbor schedule" in
    seed_peer ~base_path peer;
    if archive_gap then checkpoint_with_unreadable_entry ~base_path ~config keeper_id;
    let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
    let add claim =
      write (Remember { claim; category = Types.Fact; basis = Observed Transcript })
    in
    let correct claim =
      let draft = claim ^ " (tentative)" in
      ignore (add draft);
      write (Supersede { old = Types.memory_id_of_claim draft; claim; category = Types.Fact;
                         basis = Observed Transcript })
    in
    let start = add initial in
    let keepers_dir = Unix.realpath (Config_dir_resolver.keepers_dir_for_base_path ~base_path) in
    let module Commits = Keeper_memory_commit_notifications in
    let searches = Atomic.make [] and offered = Atomic.make false in
    let search subjects =
      let statements = List.map (fun row -> member "statement" row |> Yojson.Safe.Util.to_string) subjects in
      let prior = Atomic.get searches in
      Atomic.set searches (List.sort String.compare statements :: prior);
      if prior = [] then (
        let next = if scenario = `Continuous then correct fresh else add fresh in
        match scenario with
        | `Continuous ->
          (* Receiving an identical notice twice must not break the chain. *)
          notify_rewrite ~keepers_dir ~keeper_id ~effects:next.effects
            ~before:(next.revision - 1, next.basis) ~after:(next.revision, next.after);
          ignore (add initial)
        | `Restored ->
          ignore (write (Retract { id = Types.memory_id_of_claim initial; reason = "correction" }));
          ignore (add initial)
        | `Recovery ->
          (* Same revision, but the writer no longer attests to this step. *)
          Commits.notify_committed { keepers_dir; keeper_id; store = Ordinary; revision = next.revision }
        | `Gap ->
          (* A delayed notice cannot bridge a missing transition. *)
          notify_rewrite ~keepers_dir ~keeper_id ~effects:next.effects
            ~before:(next.revision, start.basis) ~after:(next.revision + 1, next.after);
          Commits.notify_committed { keepers_dir; keeper_id; store = Ordinary; revision = next.revision })
      else (match scenario with
        | `Continuous -> ()
        | `Restored -> check_inputs base_path (Inputs.Subject_affected, []) ["subject"]
        | `Recovery -> check_interruption base_path Notice_without_proof "notice_without_proof"
        | `Gap -> check_interruption base_path Predecessor_mismatch "predecessor_mismatch");
      search_answer (fun _ -> ["Harbor"]) subjects
    in
    let classify _ body =
      if scenario = `Continuous && not (Atomic.exchange offered true) then ignore (correct later);
      answered body
    in
    let server, assigned = scene_server ~sw ~net ~clock ~search classify in
    let around_start begin_pass =
      match scenario with
      | `Continuous ->
        start_queued ~clock ~base_url:server.base_url begin_pass ~while_waiting:(fun () ->
          ignore (correct queued);
          check int "no HTTP request before the slot returns" 0 (F.post_count server))
      | `Restored | `Gap | `Recovery ->
        publish_lane base_path [server.base_url];
        begin_pass ()
    in
    run_scene ~around_start ~sw ~clock ~base_path ~config @@ fun () ->
      if archive_gap then (
        match Curator.Status.read ~base_path with
        | Ok (Some { last_pass = Some pass; observation_retry = true; _ }) ->
          check bool "past exits remain unavailable and due for another observation" true
            (pass.inventory = Curator.Partial
               { ordinary = 0; source_bound = 0; departures = 1
               ; causes = [Workspace_memory_context.History_unreadable_entries, 1] })
        | Ok (Some _ | None) | Error _ -> fail "no retry for unreadable history");
      let plans = List.rev (Atomic.get searches) in
      match scenario with
      | `Continuous ->
        let batches = [[initial]; [fresh; queued; later]] in
        let work = work_history base_path in
        check_walk work "search" (2, 1, 0);
        check_walk work "classify" (2, 0, 0);
        check bool "the queued search was timed" true (wait_ms work "search" > 0.);
        check bool "unrelated writes caused no retirement" true (member "withdrawals" work = `Assoc []);
        check (list (list string)) "each subject is planned once across the two reads" batches plans;
        check (list (list string)) "writes during the wait, search and classification all get a new pass"
          batches (assigned ());
        check int "all five facts reached the ledger" 5 (claim_count base_path)
      | (`Restored | `Gap | `Recovery) as interrupted ->
        let work = work_history base_path in
        check_walk work "search" (2, 0, 0);
        check_walk work "classify" (1, 0, 0);
        check int "the next successful pass leaves the withdrawal visible" 1
          (work_count work "withdrawals" "input_committed");
        let section, field = match interrupted with
          | `Restored -> "input_checks", "subject"
          | `Gap -> "continuity_checks", "predecessor_mismatch"
          | `Recovery -> "continuity_checks", "notice_without_proof"
        in
        check int "the failed dependency is still known" 1 (work_count work section field);
        check (list (list string)) "the current subjects require a new plan"
          [[initial]; [initial; fresh]] plans;
        check (list (list string)) "no stale generation survives a broken chain" [[initial; fresh]] (assigned ());
        check int "only the new pass writes" 3 (claim_count base_path)
;;

(* The same two rows belong to the same Keeper. A single BM25 probe
   selects only the first. The other can still be material if the model
   was given a conflict whose survival depends on both. *)
let test_evidence_departure change () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let keeper_id = "peer" and subject = "compass" in
  let partial = match change with
    | `Past_member | `Current_members -> true
    | `Conflict | `Both | `Shown | `Unrelated -> false in
  if partial then checkpoint_with_unreadable_entry ~base_path ~config keeper_id;
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let keep claim : Ledger.pending_fact =
    ignore (write (Remember { claim; category = Types.Fact; basis = Observed Transcript }));
    { fact = Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim }; claim }
  in
  let shown = keep "marigold compass" in
  let other = keep "obsidian" in
  let first, second = match change with
    | `Conflict | `Both | `Past_member | `Current_members ->
      Ledger.Create_conflict "incompatible readings", Ledger.Join_new_conflict shown.fact
    | `Shown | `Unrelated -> Ledger.Create_claim shown.claim, Ledger.Create_claim other.claim
  in
  let ledger = Ledger.apply Ledger.empty ~selected:[shown; other]
      [{ fact = shown.fact; decision = first }; { fact = other.fact; decision = second }]
      |> Result.map_error Ledger.apply_error_to_string |> get in
  get (Ledger.save ~base_path ledger);
  let sibling = "beacon" in
  commit_facts ~base_path ~keeper_id:"observer" [subject; sibling];
  let attempts = Atomic.make [] in
  let affected = match change with
    | `Shown | `Both -> shown
    | `Conflict | `Unrelated | `Past_member | `Current_members -> other in
  let retract () =
    ignore (write (Retract { id = Types.memory_id_of_claim affected.claim; reason = "correction" }))
  in
  (* An unreadable history keeps the absent member in the ledger. A
     later touch attests to the current member alone. *)
  if change = `Past_member then retract ();
  let classify claims body =
    if List.mem subject claims then (
      let input = classification_input (user_content body) in
      let sources = Yojson.Safe.Util.(member "facts" input |> to_list |> filter_member "claim" |> filter_string) in
      let conflicts = Yojson.Safe.Util.(member "conflicts" input |> to_list) in
      let before = Atomic.get attempts in
      Atomic.set attempts ((List.sort String.compare sources, List.length conflicts) :: before);
      if before = [] then (
        if partial then ignore (keep shown.claim) else retract ())
      else match change with
        | `Unrelated -> fail "unrelated retraction retired the request"
        | `Current_members -> fail "a touch left both members current throughout"
        | `Shown -> check_inputs base_path (Inputs.Neighbor_affected, []) ["neighbor"]
        | `Conflict | `Past_member -> check_inputs base_path (Inputs.Conflict_unconfirmed, []) ["conflict"]
        | `Both -> check_inputs base_path (Inputs.Neighbor_affected, [Inputs.Conflict_unconfirmed])
                     ["neighbor"; "conflict"]);
    answered body
  in
  let server, assigned = scene_server ~sw ~net ~clock classify in
  publish_lane base_path [server.base_url];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    let sources = [sibling; subject; shown.claim] in
    let first = [sibling; subject] in
    let attempts_by_subject = match change with
      | `Unrelated | `Current_members -> [first]
      | `Shown | `Past_member -> [first; [sibling]; [subject]]
      (* A dissolved conflict returns its other member to the fresh pool. *)
      | `Conflict -> [first; [sibling]; [subject; shown.claim]]
      | `Both -> [first; [sibling]; [subject; other.claim]] in
    check (list (list string)) "the row without this dependency gets its own fresh request"
      attempts_by_subject (assigned ());
    let expected = match change with
      | `Unrelated -> [sources, 0]
      | `Current_members -> [sources, 1]
      | `Shown -> [sources, 0; [subject], 0]
      | `Conflict -> [sources, 1; [subject; shown.claim], 0]
      | `Past_member -> [sources, 1; [subject; shown.claim], 1]
      | `Both -> [sources, 1; [subject; other.claim], 0]
    in
    check (list (pair (list string) int)) "only changed evidence needs another classification"
      expected (List.rev (Atomic.get attempts));
    let final = get (Ledger.load ~base_path) in
    check bool "only confirmed departures retire support" partial
      (Option.is_some (Ledger.disposition final affected.fact));
    check int "both subjects and any surviving ungrouped source classified"
      (if partial then 2 else 3) (List.length (Ledger.claims final))
;;

(* A completed expansion, followed by a withdrawn classification. The
   original query matches one source and the translated query another.
   Only a fresh index can show that the first one is gone. *)
let test_search_after_withdrawal scenario () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let with_peer run =
    match scenario with
    | `Last_source | `Revoked ->
      with_readers base_path (fun _ person set ->
        set Authz_keeper_event.Shared_pool;
        run person (Some set))
    | `Verified | `Unverified | `Archive_gap | `Invalid -> run "peer" None
  in
  with_peer @@ fun peer_id readers ->
  let keeper_id = "pilot" in
  if scenario = `Archive_gap then checkpoint_with_unreadable_entry ~base_path ~config keeper_id;
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let peer = settled_writer ~sw ~clock ~base_path ~config peer_id in
  let remember put claim =
    put (Librarian_direct.Remember { claim; category = Types.Fact; basis = Observed Transcript })
  in
  let subject = "berthing" and removed = "marina berthing" and translated = "야간 계류 허용" in
  let original = remember write subject in
  let keep writer keeper_id claim : Ledger.pending_fact =
    ignore (remember writer claim);
    { fact = Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim }; claim }
  in
  let before = keep peer peer_id removed in
  let after = match scenario with
    | `Last_source | `Revoked ->
      let other = settled_writer ~sw ~clock ~base_path ~config "harbor" in
      keep other "harbor" translated
    | `Verified | `Unverified | `Archive_gap | `Invalid -> keep peer peer_id translated
  in
  let ledger = Ledger.apply Ledger.empty ~selected:[before; after]
      [ { fact = before.fact; decision = Create_claim removed }
      ; { fact = after.fact; decision = Create_claim translated } ]
      |> Result.map_error Ledger.apply_error_to_string |> get in
  get (Ledger.save ~base_path ledger);
  (* Reconciliation announces the committed removal before taking the
     new operator projection. At that point the withdrawn pass has already
     retained its expansion and the departed owner has no current row. *)
  let saw_removal = Atomic.make false in
  Option.iter (fun set ->
    let token = Mcp_subscriptions.register
      ~subscription_id:(`String "curator-reconciliation")
      ~filter:{ Mcp_transport_protocol.tools_list_changed = false
              ; prompts_list_changed = false; resources_list_changed = false
              ; resource_subscriptions = [Mcp_server_eio_resource.world_memory_log_uri] }
      ~send:(function
        | Mcp_subscriptions.Closing _ -> true
        | Mcp_subscriptions.Notification _ ->
          let now = get (Ledger.load ~base_path) in
          if Option.is_none (Ledger.disposition now before.fact)
             && Option.is_some (Ledger.disposition now after.fact)
             && Atomic.compare_and_set saw_removal false true
          then (if scenario = `Revoked then set Authz_keeper_event.Owner_only);
          true)
    in
    Eio.Switch.on_release sw (fun () -> Mcp_subscriptions.unregister token)) readers;
  let searches = Atomic.make 0 and attempts = Atomic.make [] in
  let search subjects =
    let first = Atomic.fetch_and_add searches 1 = 0 in
    match scenario with
    | `Invalid when first -> `OK, F.openai_response (`Assoc ["searches", `List []])
    | `Revoked when not first ->
      (* The new plan has no translation. Seeing the Korean neighbor
         again would mean retrieval still used the retired terms. *)
      search_answer (fun _ -> []) subjects
    | `Verified | `Last_source | `Revoked | `Unverified | `Archive_gap | `Invalid ->
      search_answer (fun _ -> ["계류 허용"]) subjects
  in
  let classify _ body =
    let open Yojson.Safe.Util in
    let request = classification_input (user_content body) in
    let facts = member "facts" request |> to_list |> filter_member "claim" |> filter_string in
    let unavailable = member "new_facts" request |> to_list |> List.hd
        |> member "expansion_unavailable" |> to_bool in
    let prior = Atomic.get attempts in
    Atomic.set attempts ((List.sort String.compare facts, unavailable) :: prior);
    if prior = [] then (
      (match scenario with
       | `Unverified ->
         (* Same subject and file bytes, but no proof across recovery. *)
         let keepers_dir = Unix.realpath (Config_dir_resolver.keepers_dir_for_base_path ~base_path) in
         Keeper_memory_commit_notifications.notify_committed
           { keepers_dir; keeper_id; store = Ordinary; revision = original.revision }
       | `Verified | `Last_source | `Revoked | `Archive_gap | `Invalid -> ());
      ignore (peer (Retract { id = Types.memory_id_of_claim removed; reason = "correction" })));
    answered body
  in
  let server, assigned = scene_server ~sw ~net ~clock ~search classify in
  publish_lane base_path [server.base_url];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    let first, expected = match scenario with
      | `Verified | `Last_source -> [subject; removed; translated], 1
      | `Unverified | `Archive_gap | `Revoked -> [subject; removed; translated], 2
      | `Invalid -> [subject; removed], 2
    in
    check bool "the last-source cases saw the committed removal"
      (scenario = `Last_source || scenario = `Revoked) (Atomic.get saw_removal);
    check int "only the uninterrupted, complete expansion survives" expected (Atomic.get searches);
    let work = work_history base_path in
    check_walk work "search" (expected, 0, 0);
    check_walk work "classify" (2, 0, 0);
    check int "one withdrawal even with multiple broken checks" 1
      (work_count work "withdrawals" "input_committed");
    check int "only the validated reuse counts" (if expected = 1 then 1 else 0)
      (member "search_reuses" work |> Yojson.Safe.Util.to_int);
    check (list (list string)) "the classifier always decides again"
      [[subject]; [subject]] (assigned ());
    let fresh = if scenario = `Revoked then [subject] else [subject; translated] in
    check (list (pair (list string) bool)) "fresh sources and correct fallback state"
      [ List.sort String.compare first, scenario = `Invalid
      ; List.sort String.compare fresh, false ]
      (List.rev (Atomic.get attempts));
    let final = get (Ledger.load ~base_path) in
    check bool "retracted evidence is absent" true (Option.is_none (Ledger.disposition final before.fact));
    check int "only the surviving claim and fresh decision" 2 (List.length (Ledger.claims final));
    let report = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
        |> Result.map_error Log_store.error_to_string |> get in
    check int "a single assignment and a single retraction" 2 (List.length report.committed_changes)
;;

(* A real revision can pass through a subsequent direct replacement.
   Both the original and the intermediate can return under their own
   ids, leaving the current subject in place but changing its ancestry. *)
let test_previous_claims restored () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let keeper_id = "crossing" and trace_id = "harbor-duty" in
  let memory = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let turns = Workspace.keepers_runtime_dir config in
  Fs_compat.mkdir_p memory;
  Fs_compat.mkdir_p turns;
  let first, second = match Masc_test_deps.write_closed_turn_log
      ~keepers_dir:turns ~keeper_name:keeper_id ~trace_id [1; 2] with
    | [first; second] -> first, second
    | _ -> fail "expected two completed source units" in
  let old = "opens at noon" and via = "opens at noon local time" and current = "opens at twelve UTC" in
  let other = "the clock uses local time" in
  let prior = "last crossing at sunset" and sibling = "last crossing before sunset" in
  let id = Types.memory_id_of_claim in
  let statement claim : Librarian_answer.new_fact =
    { claim; category = Types.Fact; basis = Observed Transcript; from_units = ["turn"] } in
  let record = Masc_test_deps.commit_memory_read ~config ~keeper_name:keeper_id ~trace_id ~working_state:Keep in
  let change_close = Librarian_answer.Revise { ref_ = "close"; into = statement sibling } in
  (match restored with
   | `Original | `Intermediate ->
     record ~ops:[Add (statement old); Add (statement prior)] first;
     record ~memory:["open", id old; "close", id prior]
       ~ops:[Revise { ref_ = "open"; into = statement via }; change_close] second
   | `Unlinked | `Contributing ->
     (* The same two paths merge. Only the ledger below decides whether
        the second one supplied a previous claim. *)
     record ~ops:[Add (statement old); Add (statement other); Add (statement prior)] first;
     record ~memory:["open", id old; "clock", id other; "close", id prior]
       ~ops:[Merge { refs = ["open"; "clock"]; into = statement via }; change_close] second);
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let add claim = ignore (write (Remember { claim; category = Types.Fact; basis = Observed Transcript })) in
  ignore (write (Supersede { old = id via; claim = current; category = Types.Fact;
                             basis = Observed Transcript }));
  seed_peer ~base_path "mooring";
  let fact claim = Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim } in
  let selected, decisions =
    let selected = List.map (fun claim -> { Ledger.fact = fact claim; claim }) [old; prior] in
    let decisions = List.map (fun claim -> { Ledger.fact = fact claim; decision = Ledger.Create_claim claim })
        [old; prior] in
    match restored with
    | `Original | `Intermediate | `Unlinked -> selected, decisions
    | `Contributing ->
      { Ledger.fact = fact other; claim = other } :: selected,
      { Ledger.fact = fact other; decision = Ledger.Join_new_claim (fact old) } :: decisions
  in
  let ledger = Ledger.apply (get (Ledger.load ~base_path)) ~selected decisions
      |> Result.map_error Ledger.apply_error_to_string |> get in
  get (Ledger.save ~base_path ledger);
  let visits = Atomic.make [] and asked = Atomic.make false in
  let unrelated = "a new buoy" in
  let search subjects =
    if not (Atomic.exchange asked true) then add unrelated;
    search_answer (fun _ -> []) subjects
  in
  let classify _ body =
    let open Yojson.Safe.Util in
    let request = classification_input (user_content body) in
    let text table local =
      member table request |> to_list |> List.find (fun row -> member "id" row = local)
      |> member "claim" |> to_string in
    let row item =
      text "facts" (member "id" item),
      member "previous_claims" item |> to_list |> List.map (text "claims") in
    let rows = member "new_facts" request |> to_list |> List.map row |> List.sort Stdlib.compare in
    let seen = Atomic.get visits in
    Atomic.set visits (rows :: seen);
    (match seen with
     | [] -> add (match restored with
         | `Original -> old | `Intermediate -> via | `Unlinked | `Contributing -> other)
     | [_] when restored = `Unlinked -> ()
     | [_] -> check_inputs base_path (Inputs.Previous_claims_unconfirmed, []) ["previous_claims"]
     | _ :: _ :: _ -> ());
    answered body
  in
  let server, _ = scene_server ~sw ~net ~clock ~search classify in
  publish_lane base_path [server.base_url];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    let sort = List.sort Stdlib.compare in
    let later = match restored with
      | `Unlinked -> [sort [other, []; unrelated, []]]
      | `Contributing -> [[sibling, [prior]]; sort [current, [old]; unrelated, []]]
      | `Original -> [[sibling, [prior]]; sort [current, []; unrelated, []]]
      | `Intermediate -> [[sibling, [prior]]; sort [current, []; unrelated, []; via, [old]]] in
    check (list (list (pair string (list string)))) "only an actual interruption changes grouping and links"
      (sort [current, [old]; sibling, [prior]] :: later)
      (List.rev (Atomic.get visits));
    let ledger = get (Ledger.load ~base_path) in
    List.iter (fun claim ->
      check bool "the fresh answer reached the ledger" true
        (Option.is_some (Ledger.disposition ledger (fact claim)))) [current; sibling; unrelated]
;;

let test_restored_predecessor () =
  with_fixture @@ fun ~sw ~net:_ ~clock ~base_path ~config ->
  let module Request = Workspace_memory_request in
  let module Context = Workspace_memory_context in
  let module Commits = Keeper_memory_commit_notifications in
  let keeper_id = "clock" in
  let write = settled_writer ~sw ~clock ~base_path ~config keeper_id in
  let add claim = ignore (write (Remember { claim; category = Types.Fact; basis = Observed Transcript })) in
  let earlier = Types.observed ~claim:"opens at noon" ~category:Types.Fact ~now:0.
      ~origin:{ kind = Types.Authored; trace_id = "earlier" } in
  let current = "opens at noon UTC" in
  add current;
  add "last entry at sunset";
  let context = get (Context.collect ~base_path) in
  (* Supply a past revision in the inventory. The writer then publishes
     a touch and the return of the earlier version under its own id. *)
  let fact = Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex earlier.claim } in
  let ledger = Ledger.apply Ledger.empty ~selected:[{ fact; claim = earlier.claim }]
      [{ fact; decision = Create_claim earlier.claim }] |> Result.map_error Ledger.apply_error_to_string |> get in
  let keeper = List.find (fun (k : Context.keeper) -> k.keeper_id = keeper_id) (Context.keepers context) in
  let absorbed = [{ Context.earlier; into = Types.memory_id_of_claim current }] in
  let departures = Context.Available { Context.absorbed; extent = Full; molted = [] } in
  let read = Ledger.reconcile ledger [{ keeper with departures }] in
  let batch = match Request.prepare ~search:Request.Selected_only ~render:(fun json -> Ok (Yojson.Safe.to_string json))
      ~ledger ~current:read.current_facts ~pending:read.new_facts ~previous_claims:(Ledger.previous_claim_ids read)
      ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0) with
    | Ok (Some batch) -> batch
    | Ok None | Error _ -> fail "expected a request for the revision" in
  check int "earlier claim is shown" 1 (List.length (Request.claim_ids batch));
  let required = Inputs.required ~ledger batch in
  let captured = Inputs.capture ~bases:(Context.ordinary_bases context) read in
  let seen = ref (Inputs.install ~during_read:Inputs.empty captured) in
  let unsubscribe = Commits.subscribe_with_rewrites (fun event proof ->
      if event.keeper_id = keeper_id then seen := Inputs.observe event proof !seen) in
  Fun.protect ~finally:unsubscribe (fun () ->
    add current;
    check bool "last_seen leaves the link in place" true (Option.is_none (Inputs.losses !seen required));
    add earlier.claim;
    check bool "a returning predecessor changes the link without removing the subject" true
      (Inputs.losses !seen required = Some (Inputs.Previous_claims_unconfirmed, []));
    let affected = Inputs.affected_subjects !seen ~ledger batch in
    check bool "only the row with a previous claim needs rechecking" true
      (affected = [Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex current }]))
;;

let count_of claims asked = List.length (List.filter (( = ) claims) asked)

let test_in_process_pipeline_and_mcp_resources () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let received_uris = ref [] in
    let token =
      Mcp_subscriptions.register
        ~subscription_id:(`Int 1)
        ~filter:
          { Mcp_transport_protocol.tools_list_changed = false
          ; prompts_list_changed = false
          ; resources_list_changed = false
          ; resource_subscriptions =
              [ Mcp_server_eio_resource.world_memory_claims_uri
              ; Mcp_server_eio_resource.world_memory_log_uri
              ]
          }
        ~send:(function
          | Mcp_subscriptions.Notification msg ->
            let uri = member "params" msg |> member "uri" |> Yojson.Safe.Util.to_string in
            received_uris := uri :: !received_uris;
            true
          | Mcp_subscriptions.Closing _ -> true)
    in
    Fun.protect ~finally:(fun () -> Mcp_subscriptions.unregister token) (fun () ->
      let bad_server =
        F.start_server ~sw ~net ~clock
          (F.Reply_with (fun _ body -> `OK, F.openai_response (classification_response ~bad:true body)))
      in
      let good_server =
        F.start_server ~sw ~net ~clock
          (F.Reply_with (fun _ body -> `OK, F.openai_response (classification_response ~bad:false body)))
      in
      publish_lane base_path [ bad_server.base_url; good_server.base_url ];
      commit_facts ~base_path ~keeper_id:"writer"
        [ "Dune compiles masc cleanly"; "Rocq proofs run in CI" ];
      run_scene ~sw ~clock ~base_path ~config (fun () ->
        check int "the good candidate classified both facts, and nothing more was asked" 1
          (F.post_count good_server);
        check int "both facts are claims of the ledger" 2 (claim_count base_path);
        let log_report =
          Log_store.recover_file ~path:(Log_store.log_path ~base_path)
          |> Result.map_error Log_store.error_to_string
          |> get
        in
        check int "no incomplete log batches" 0 (List.length log_report.incomplete_batches);
        check int "the two-phase log committed one change a fact" 2
          (List.length log_report.committed_changes);
        check bool "MCP notified world-memory/claims" true
          (List.mem Mcp_server_eio_resource.world_memory_claims_uri !received_uris);
        check bool "MCP notified world-memory/log" true
          (List.mem Mcp_server_eio_resource.world_memory_log_uri !received_uris);
        (* Verify MCP 2026-07-28 resource reads *)
        let state = Mcp_server.For_testing.create_state ~base_path in
        let read_resource uri =
          let resp =
            Mcp_server_eio_resource.handle_read_resource_eio
              ~sender:Masc_test_deps.operator_principal
              state
              (`Int 1)
              (Some (`Assoc [ "uri", `String uri ]))
          in
          let text =
            member "result" resp |> member "contents" |> Yojson.Safe.Util.index 0 |> member "text"
            |> Yojson.Safe.Util.to_string
          in
          Yojson.Safe.from_string text
        in
        let claims_json = read_resource Mcp_server_eio_resource.world_memory_claims_uri in
        check string "claims resource status available" "available"
          (member "status" claims_json |> Yojson.Safe.Util.to_string);
        check int "claims resource shows both claims" 2
          (member "claims" claims_json |> Yojson.Safe.Util.to_list |> List.length);
        let log_json = read_resource Mcp_server_eio_resource.world_memory_log_uri in
        check bool "log resource shows committed_changes" true
          (member "committed_changes" log_json |> Yojson.Safe.Util.to_list <> []);
        let page1 =
          read_resource (Mcp_server_eio_resource.world_memory_log_uri ^ "?since_seq=0&limit=1")
        in
        let p1_changes = member "committed_changes" page1 |> Yojson.Safe.Util.to_list in
        check int "world-memory/log limit=1 returns 1 change" 1 (List.length p1_changes);
        check bool "world-memory/log page1 reports has_more" true
          (member "has_more" page1 |> Yojson.Safe.Util.to_bool);
        let cursor1 = member "next_since_seq" page1 |> Yojson.Safe.Util.to_int in
        check bool "next_since_seq advances" true (cursor1 > 0);
        let page2 =
          read_resource
            (Printf.sprintf "%s?since_seq=%d&limit=1"
               Mcp_server_eio_resource.world_memory_log_uri cursor1)
        in
        let p2_changes = member "committed_changes" page2 |> Yojson.Safe.Util.to_list in
        check int "world-memory/log page2 returns next change" 1 (List.length p2_changes);
        let p2_seq = List.hd p2_changes |> member "seq" |> Yojson.Safe.Util.to_int in
        check bool "page2 advances strictly past cursor1" true (p2_seq > cursor1))))
;;

let measured_target catalog slot =
  let module Exact = Agent_core.Exact_output in
  let target = Result.get_ok (Exact.admit_target_ref catalog slot) in
  let target = Exact.admitted_target_with_max_tokens target F.fixture_max_output_tokens in
  let budget = Result.get_ok (Llm_provider.Input_budget.resolve (Exact.projection_target target).config) in
  let observation : Runtime_exact_output_registry.runtime_observation =
    { candidate = Runtime_candidate_backpressure.create_candidate ~binding:(Http_binding_unavailable slot)
    ; quota_scope = Runtime_quota_window.scope_of_credential ~provider_id:slot None
    ; window = Some budget.max_context_tokens }
  in
  budget, (slot, observation)
;;

let counted n = `OK, Yojson.Safe.to_string (`Assoc ["input_tokens", `Int n])

let measured_answer ~slot ~limit result =
  let text = Yojson.Safe.to_string result in
  `OK, Yojson.Safe.to_string (`Assoc [
    "id", `String "curator-answer"; "type", `String "message"; "role", `String "assistant";
    "model", `String slot; "stop_reason", `String "end_turn";
    "content", `List [`Assoc ["type", `String "text"; "text", `String text]];
    "usage", `Assoc ["input_tokens", `Int limit; "output_tokens", `Int 1]])
;;

(* Both statements have the same byte length and individually exceed the
   packing target. The first measurement either refuses input by one token
   or is unreadable. Only the latter may return on a tick. *)
let test_singleton_admission ~unavailable () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let module Budget = Llm_provider.Input_budget in
  let slot = "measured-curator" in
  let input_limit = Atomic.make None in
  let reply index body =
    let limit = Option.get (Atomic.get input_limit) in
    match Curator.Status.read ~base_path with
    | Ok (Some { activity = Walking_lane { stage = Measuring_input id; _ }; _ }) when id = slot ->
      if index = 0 && unavailable then `OK, "{}"
      else counted (if index = 0 then limit + 1 else limit)
    | Ok (Some { activity = Walking_lane { stage = Dispatching_http id; _ }; _ }) when id = slot ->
      let input = classification_input (user_content body) in
      let subject = member "new_facts" input |> Yojson.Safe.Util.to_list |> List.hd in
      let value = Printf.sprintf "accepted %d" index in
      let decision = `Assoc ["fact_id", member "id" subject; "kind", `String "create_claim"; "value", `String value] in
      measured_answer ~slot ~limit (`Assoc ["decisions", `List [decision]])
    | _ -> fail "no current candidate at the measurement or generation endpoint"
  in
  let server = F.start_server ~sw ~net ~clock (F.Reply_with reply) in
  let catalog = F.resolver_snapshot ~requires_token_measurement:true ~source:base_path
      [{ F.id = slot; base_url = server.base_url }] in
  let budget, observation = measured_target catalog slot in
  Atomic.set input_limit (Some (Budget.to_int budget.max_input_tokens));
  ignore (F.publish_registry ~runtime_observations:[observation] ~lane_id:curator_lane_id
    ~slot_ids:[slot] catalog);
  let keeper_id = "station" in
  let word = "측정" in
  let subject = String.concat "" (List.init (budget.max_context_tokens / String.length word) (fun _ -> word)) in
  let facts = [subject ^ " 오늘"; subject ^ " 내일"] in
  let identity claim =
    Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim }
  in
  commit_facts ~base_path ~keeper_id facts;
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    let measure = "/v1/messages/count_tokens" and generate = "/v1/messages" in
    check (list string) "only the admitted subject reaches generation"
      [measure; measure; generate] (F.request_paths server);
    let first, second = match List.map selected_claims (F.request_bodies server) with
      | [[first]; [second]; [sent]] when second = sent -> first, second
      | _ -> fail "expected independent measurements and the second full subject"
    in
    check bool "neither subject was truncated, duplicated or replaced" true
      (List.sort String.compare [first; second] = List.sort String.compare facts);
    let ledger = get (Ledger.load ~base_path) in
    check bool "no decision for the unadmitted input" true
      (Option.is_none (Ledger.disposition ledger (identity first)));
    check bool "the second fact was classified in the same pass" true
      (Option.is_some (Ledger.disposition ledger (identity second)));
    let state = snapshot base_path in
    check bool "only a measured rejection sets a fact aside" true
      (state.set_aside = if unavailable then [] else [identity first]);
    check bool "only the missing measurement needs a retry" unavailable state.observation_retry;
    if unavailable then (
      tick ~clock base_path;
      check (list string) "one measurement and generation after recovery"
        [measure; measure; generate; measure; generate] (F.request_paths server);
      check int "both independent decisions reached the ledger" 2 (claim_count base_path))
;;

(* The first slot gets the full prompt and returns 413 or 503. Other
   slots report excess before dispatch. Let the search itself supply
   all four neighbors via a translation. *)
let test_evidence_preflight scenario () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let authority run =
    if scenario = `Revoked then
      with_readers base_path (fun _ person set ->
        set Authz_keeper_event.Shared_pool;
        run person (fun () -> set Authz_keeper_event.Owner_only))
    else
      run "captain" (fun () -> commit_facts ~base_path ~keeper_id:"captain" [])
  in
  authority @@ fun keeper_id withdraw ->
  let open Yojson.Safe.Util in
  let sent = "delivered" and measured = "measured" in
  let smallest = "narrowest" and extra = Atomic.make [] in
  let subject = "야간 입항 허가" in
  let peers = ["Harbor tide"; "Harbor lights"; "Harbor ferry"; "Harbor entry"] in
  let depth = List.length peers in
  let limit = Atomic.make None and recovered = Atomic.make false in
  let readings = Atomic.make [] and dispatched = Atomic.make [] and plans = Atomic.make 0 in
  let note log value = Atomic.set log (value :: Atomic.get log) in
  let evidence input =
    let row = member "new_facts" input |> to_list |> List.hd in
    let shown = member "facts" input |> to_list
        |> List.map (fun row -> member "id" row, member "claim" row |> to_string) in
    let selected = List.assoc (member "id" row) shown in
    let peers = member "neighbors" row |> to_list |> List.map (fun id -> List.assoc id shown) in
    selected, peers, (member "omitted_neighbors" row |> to_int), List.length shown
  in
  let reply slot _ body =
    let limit = Option.get (Atomic.get limit) in
    let answer = measured_answer ~slot ~limit in
    let input = classification_input (user_content body) in
    let subjects = member "subjects" input in
    let target = selected_claims body = [subject] in
    match Curator.Status.read ~base_path with
    | Ok (Some { activity = Walking_lane { stage = Measuring_input id; _ }; _ }) when id = slot ->
      if not target || slot = sent then counted limit
      else if slot = smallest then (
        note extra (evidence input);
        counted (limit + 1))
      else (
        let (_, kept, _, _) as record = evidence input in
        note readings record;
        match scenario, List.length kept with
        | `Lost, _ when Atomic.get recovered -> counted limit
        | `Lost, 2 -> `OK, "{}"
        | (`Revoked | `Removed), 2 -> withdraw (); counted limit
        | (`Fits | `Busy), 1 -> counted limit
        | _ -> counted (limit + 1))
    | Ok (Some { activity = Walking_lane { stage = Dispatching_http id; _ }; _ }) when id = slot ->
      (match subjects with
       | `List [item] ->
         ignore (Atomic.fetch_and_add plans 1);
         let search = `Assoc ["fact_id", member "id" item; "per_query", `Int depth;
                              "alternatives", `List [`String "Harbor"]] in
         answer (`Assoc ["searches", `List [search]])
       | `Null ->
         if target then note dispatched (slot, evidence input);
         if slot = sent && target then (if scenario = `Busy then overloaded else too_large)
         else answer (classification_response body)
       | _ -> fail "unexpected plan subjects")
    | _ -> fail "measurement or dispatch should name the active candidate"
  in
  let start id =
    let server = F.start_server ~sw ~net ~clock (F.Reply_with (reply id)) in
    { F.id; base_url = server.base_url }
  in
  let slots = if scenario = `Refused then [sent; smallest; measured] else [sent; measured] in
  let catalog = F.resolver_snapshot ~requires_token_measurement:true ~source:base_path
      ~context_windows:(List.map (fun id -> id, 65_536) slots) (List.map start slots) in
  let budgets, runtime_observations = List.split (List.map (measured_target catalog) slots) in
  Atomic.set limit (Some (Llm_provider.Input_budget.to_int (List.hd budgets).max_input_tokens));
  ignore (F.publish_registry ~runtime_observations ~lane_id:curator_lane_id ~slot_ids:slots catalog);
  commit_facts ~base_path ~keeper_id:"pilot" peers;
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
    check int "the four originals are available" depth (claim_count base_path);
    after_pass ~clock base_path (fun () -> commit_facts ~base_path ~keeper_id [subject]);
    let frames = List.rev (Atomic.get readings) in
    let _, order, _, _ = List.hd frames in
    check (list string) "the plan found the other language" (List.sort String.compare peers)
      (List.sort String.compare order);
    let expected n = subject, List.take n order, depth - n, 1 + n in
    let sizes = match scenario with
      | `Fits | `Busy -> [4; 2; 1]
      | `Refused -> [4; 2; 1; 0]
      | `Lost | `Removed | `Revoked -> [4; 2] in
    check bool "each measurement keeps the exact prefix and counts all omissions"
      true (frames = List.map expected sizes);
    if scenario = `Refused then
      check bool "both unsent slots must reach the bare subject before a veto" true
        (List.rev (Atomic.get extra) = frames);
    check int "fitting never repeats the planner" 1 (Atomic.get plans);
    let before = snapshot base_path in
    if scenario <> `Revoked && scenario <> `Removed then
      check bool "a lost measurement may return on a tick" (scenario = `Lost) before.observation_retry;
    check int "only refusal of the irreducible subject can set it aside"
      (if scenario = `Refused then 1 else 0) (List.length before.set_aside);
    if scenario = `Lost then (
      check int "lost measurement did not generate" depth (claim_count base_path);
      Atomic.set recovered true;
      tick ~clock base_path);
    let generations = match scenario with
      | `Fits | `Busy -> [measured, expected 1]
      | `Refused | `Removed | `Revoked -> []
      | `Lost -> [measured, expected depth]
    in
    check bool "no generation replay, even after a later tick" true
      (List.rev (Atomic.get dispatched) = (sent, expected depth) :: generations);
    check int "only the answered subject advanced" (depth + List.length generations) (claim_count base_path);
    match Curator.Status.read ~base_path with
    | Ok (Some { last_pass = Some pass; _ }) ->
      check_depths (if generations = [] then [] else [depth, 1, 0]) (recorded_coverage base_path);
      check int "recorded omissions describe the admitted answer alone"
        (if scenario = `Fits || scenario = `Busy then depth - 1 else 0) pass.coverage.omitted_neighbors
    | _ -> fail "expected the end of the classification pass"
;;

(* Inspect what Exact actually asks the HTTP model to return. The
   permitted decisions depend on the subjects and evidence in that call. *)
let test_exact_selection_after_split () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let visits = ref [] in
  let serve _ body =
    let input, schema = match user_messages body with
      | [request; instruction] -> classification_input request, classification_input instruction
      | _ -> fail "expected a request followed by the Exact JSON instruction"
    in
    let require_rows field rows =
      let open Yojson.Safe.Util in
      let array = schema |> member "properties" |> member field in
      let length = List.length rows in
      check (pair int int) "the wire schema requires this selection's length" (length, length)
        (member "minItems" array |> to_int, member "maxItems" array |> to_int);
      visits := (field, length) :: !visits;
      let fields = array |> member "items" |> member "properties" in
      let ids = List.map (fun row -> member "id" row |> to_string) rows in
      let allowed = fields |> member "fact_id" |> member "enum" |> to_list |> List.map to_string in
      check (list string) "only the actual subjects are legal IDs on this request" ids allowed;
      fields
    in
    match member "subjects" input with
    | `List subjects ->
      let fields = require_rows "searches" subjects in
      let limits = member "limits_per_subject" input in
      let bound key = member key limits |> Yojson.Safe.Util.to_int in
      check int "the provider receives the query byte allowance"
        World_memory_search.max_query_bytes (bound "alternative_bytes");
      check int "the supplied word budget applies across all alternatives"
        World_memory_search.max_words (bound "alternative_words");
      check int "per-query depth cannot exceed the shared result allowance"
        (bound "total_results")
        (fields |> member "per_query" |> member "maximum" |> Yojson.Safe.Util.to_int);
      search_answer (fun _ -> []) subjects
    | `Null ->
      let rows = member "new_facts" input |> Yojson.Safe.Util.to_list in
      let fields = require_rows "decisions" rows in
      let kinds = fields |> member "kind" |> member "enum" |> Yojson.Safe.Util.to_list
                  |> List.map Yojson.Safe.Util.to_string in
      let available name = List.mem name kinds in
      check bool "joining an existing claim needs a displayed target"
        (member "claims" input <> `List []) (available "join_claim");
      check bool "no conflict was offered" false (available "join_conflict");
      let pair = List.length rows = 2 in
      if pair then
        check bool "the classifier also saw a neighbor outside the allowed IDs" true
          (List.length (Yojson.Safe.Util.to_list (member "facts" input)) > List.length rows);
      List.iter (fun name ->
        check bool "new groups require another selected subject" pair (available name))
        ["join_new_claim"; "create_conflict"; "join_new_conflict"];
      if pair then too_large else answered body
    | _ -> fail "unexpected input"
  in
  let server = F.start_server ~sw ~net ~clock (F.Reply_with serve) in
  publish_lane base_path [server.base_url];
  commit_facts ~base_path ~keeper_id:"pilot" ["Harbor"];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
  after_pass ~clock base_path (fun () ->
    commit_facts ~base_path ~keeper_id:"writer" ["Harbor east"; "Harbor west"]);
  check (list (pair string int)) "the retry uses each half's schema without repeating the search"
    ["decisions", 1; "searches", 2; "decisions", 2; "decisions", 1; "decisions", 1]
    (List.rev !visits);
  check int "the accepted answers became claims" 3 (claim_count base_path)
;;

(* A size refusal narrows the batch, and the size it came down to is kept:
   the next commit's facts go one at a time. *)
let test_capacity_refusal_bisects_batch () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked =
      scene_server ~sw ~net ~clock (fun claims body ->
        if List.length claims > 1 then too_large else answered body)
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one"; "Fact two"; "Fact three" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "all 3 facts survived capacity bisection" 3 (claim_count base_path);
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"reviewer" [ "Fact four"; "Fact five"; "Fact six" ]);
      check int "the next facts are classified" 6 (claim_count base_path);
      check int "no batch over the kept size is sent again" 1
        (List.length (List.filter (fun claims -> List.length claims > 1) (asked ())))))
;;

(* The slot has already established a one-fact frame. Two successive
   writes invalidate entire requests while all three claims stay pending.
   A third claim must reach the ledger before either old request repeats. *)
let test_withdrawn_frames_take_turns () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let pending = ["harbor entrance"; "canal ferry"; "foot bridge"] in
  let write () = commit_facts ~base_path ~keeper_id:"pilot" pending in
  let phase = Atomic.make `Warm in
  let plans = ref [] in
  let search subjects =
    let statements = List.map Yojson.Safe.Util.(fun row -> member "statement" row |> to_string) subjects in
    plans := statements :: !plans;
    if Atomic.compare_and_set phase `Search `Classify then write ();
    search_answer (fun _ -> []) subjects
  in
  let classify claims body =
    match claims with
    | [_] ->
      if Atomic.compare_and_set phase `Classify `Finish then write ();
      answered body
    | [] | _ :: _ :: _ -> too_large
  in
  let server, assigned = scene_server ~sw ~net ~clock ~search classify in
  publish_lane base_path [server.base_url];
  commit_facts ~base_path ~keeper_id:"engineer" ["engine room"; "navigation log"];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
  check int "the smaller requests were recorded" 2 (claim_count base_path);
  let before = List.length (assigned ()) in
  plans := [];
  Atomic.set phase `Search;
  after_pass ~clock base_path write;
  (match List.rev !plans with
   | [[first]; [second]; [third]; [again]; [last]] ->
     check (list string) "all pending sources got a turn before any repeated"
       (List.sort String.compare pending) (List.sort String.compare [first; second; third]);
     check (pair string string) "the withdrawn frames were retried in order" (first, second) (again, last);
     check (list (list string)) "the stale search was discarded and the stale classification was redone"
       [[second]; [third]; [first]; [second]] (List.drop before (assigned ()))
   | _ -> fail "expected two withdrawals and three fresh searches");
  check int "no input interruption became a refusal" 0 (set_aside base_path);
  check int "all three pending claims were classified" 5 (claim_count base_path);
  let log = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
      |> Result.map_error Log_store.error_to_string |> get in
  check int "the withdrawn answers added no decisions" 5 (List.length log.committed_changes)
;;

(* A 400 narrows the batch and its halves are answered. A refusal with no
   size keeps no size: the next commit's facts go as one batch. *)
let test_unsized_refusal_keeps_no_size () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let first = Atomic.make true in
    let server, asked =
      scene_server ~sw ~net ~clock (fun _ body ->
        if Atomic.exchange first false then bad_request else answered body)
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one"; "Fact two"; "Fact three" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"reviewer" [ "Fact four"; "Fact five"; "Fact six" ]);
      check (list int) "narrowed once, then one batch" [ 3; 1; 2; 3 ]
        (List.map List.length (asked ()));
      check int "every fact is classified" 6 (claim_count base_path)))
;;

(* A 400 on every request that holds one Keeper's fact. The other facts are
   classified in the same pass; that fact is asked alone once and set aside,
   and the tick has nothing to wake for. *)
let test_refused_fact_is_set_aside () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    (* What the operator status said while the slot held each request. *)
    let during_requests = Atomic.make [] in
    let rec note activity =
      let seen = Atomic.get during_requests in
      if not (Atomic.compare_and_set during_requests seen (activity :: seen)) then note activity
    in
    let server, asked =
      scene_server ~sw ~net ~clock (fun claims body ->
        (match Curator.Status.read ~base_path with
         | Ok (Some status) -> note (Some status.activity)
         | Ok None | Error _ -> note None);
        if List.mem "Poison fact" claims then bad_request else answered body)
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"first" [ "Fact one" ];
    commit_facts ~base_path ~keeper_id:"second" [ "Fact two" ];
    commit_facts ~base_path ~keeper_id:"third" [ "Poison fact" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "the other facts are classified" 2 (claim_count base_path);
      check int "the refused fact is set aside" 1 (set_aside base_path);
      check int "the refused fact is asked alone once" 1 (count_of [ "Poison fact" ] (asked ()));
      check string "the pass drained" "drained" (classification_end base_path);
      check bool "the tick has nothing to wake for" false (snapshot base_path).observation_retry;
      (* The operator status reads the same owner without waking it. *)
      match Curator.Status.read ~base_path with
      | Error detail -> fail detail
      | Ok None -> fail "curator owner missing from the status"
      | Ok (Some status) ->
        check bool "no pass runs, so the owner waits" true (status.activity = Curator.Waiting);
        check int "the status counts the fact set aside" 1 status.set_aside;
        check_progress "a set-aside subject has no recorded assignment" (3, 2) (last_progress base_path);
        check bool "the status names the pass that drained" true
          (match status.last_pass with
           | Some pass -> pass.outcome = Curator.Ended Curator.Drained
           | None -> false);
        let json = Curator.Status.to_json status in
        check string "the JSON names the activity" "waiting"
          Yojson.Safe.Util.(json |> member "activity" |> member "kind" |> to_string);
        check string "the JSON names how the last pass ended" "drained"
          Yojson.Safe.Util.(
            json |> member "last_pass" |> member "outcome" |> member "classification"
            |> member "kind" |> to_string);
        let seen = Atomic.get during_requests in
        check bool "the slot was asked" true (seen <> []);
        check bool "while a slot holds a request, the owner walks the lane for it" true
          (List.for_all
             (function
               | Some (Curator.Walking_lane { facts; stage; _ }) ->
                 (match stage with
                  | Curator.Dispatching_http _ -> facts >= 1
                  | Choosing_slot | Waiting_for_slot _ | Measuring_input _ | Running_client _ -> false)
               | Some
                   ( Curator.Waiting | Curator.Reading_stores _ | Curator.Preparing_request _
                   | Curator.Recording_answer _ )
               | None -> false)
             seen)))
;;

(* The model has not answered yet, so neither an assignment nor a new World
   revision can explain the first read. The same subscriber follows the
   job to idle without another Keeper commit. *)
let test_curator_observer () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let changed = Change_signal.create () in
  let callback (event : Sse.external_event) =
    if Server_change_stream.concerns ~topics:[`Memory_curator] event
       && Sse_event.dashboard_observation_changed_payload_of_json event.ext_payload
          = Ok { topic = `Memory_curator; scope = `Workspace }
    then Change_signal.announce changed
  in
  let id = "curator-status:" ^ Random_id.uuid_v7 () in
  Sse.subscribe_external ~id ~may_read:(fun _ -> true) ~callback ();
  Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external id);
  let mono_clock = Option.get (Eio_context.get_mono_clock_opt ()) in
  Server_dashboard_observation_broadcast.install ~config ~sw ~mono_clock;
  let after_notice accept =
    Eio.Time.with_timeout_exn clock F.fixture_wait_seconds @@ fun () ->
    let rec next () =
      Change_signal.await changed;
      match Curator.Status.read ~base_path with
      | Ok (Some state) when accept state -> state
      | Ok _ -> next ()
      | Error detail -> fail detail
    in
    next ()
  in
  let held, release = Eio.Promise.create () in
  let server, asked = scene_server ~sw ~net ~clock (fun _ body ->
    Eio.Promise.await held;
    answered body) in
  publish_lane base_path [server.base_url];
  commit_facts ~base_path ~keeper_id:"observer-source" ["Unpublished observation"];
  Curator.start ~sw ~config;
  Fun.protect ~finally:(fun () ->
    ignore (Eio.Promise.try_resolve release ());
    Curator.For_testing.stop ~base_path) @@ fun () ->
  let running = after_notice (fun state ->
    match state.activity with
    | Walking_lane { stage = Dispatching_http _; _ } -> true
    | Walking_lane { stage = (Choosing_slot | Waiting_for_slot _ | Measuring_input _
                              | Running_client _); _ }
    | Waiting | Reading_stores _ | Preparing_request _ | Recording_answer _ -> false) in
  check bool "the live notice precedes publication" true
    (running.in_flight && Option.is_none running.last_pass && claim_count base_path = 0);
  check_progress "a live search or classification is not a confirmation" (1, 0)
    (Curator.Status.to_json running |> member "current_progress");
  Change_signal.clear changed;
  Eio.Promise.resolve release ();
  let ended = after_notice (fun state -> state.activity = Curator.Waiting && not state.in_flight) in
  check bool "the final notice names the completed pass" true
    (match ended.last_pass with
     | Some pass -> pass.outcome = Curator.Ended Curator.Drained
     | None -> false);
  check int "the decision is visible on notification" 1 (claim_count base_path);
  check_progress "the final notice moves the confirmation to its pass" (1, 1)
    (Curator.Status.to_json ended |> member "last_pass" |> member "progress");
  check (list (list string)) "observing progress never reruns the model"
    [["Unpublished observation"]] (asked ())
;;

(* A 400 on every request. With one slot, N facts take 2N - 1 requests and
   are all set aside. Another Keeper's commit asks only its own fact, and a
   newly saved prompt is asked about every fact again. *)
let test_every_request_refused () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked = scene_server ~sw ~net ~clock (fun _ _ -> bad_request) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one"; "Fact two"; "Fact three" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "2N - 1 requests for three facts" 5 (List.length (asked ()));
      check int "every fact is set aside" 3 (set_aside base_path);
      check int "nothing is classified" 0 (claim_count base_path);
      check bool "the tick has nothing to wake for" false (snapshot base_path).observation_retry;
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"reviewer" [ "Fact four" ]);
      check (list (list string)) "a commit asks only the new fact" [ [ "Fact four" ] ]
        (List.filteri (fun index _ -> index >= 5) (asked ()));
      check int "the new fact is set aside too" 4 (set_aside base_path);
      after_pass ~clock base_path (fun () ->
        let key = Prompt_names.workspace_memory_curator in
        let prompt = Option.get (Prompt_registry.find_prompt key) in
        match
          Prompt_override_write.write
            ~refresh_curator:Curator.request ~base_path ~revision:prompt.revision key
            (Some "Classify each new fact.\n\n{{workspace_memory_changes}}")
        with
        | Ok (Prompt_override_write.Written { curator_refresh }) ->
          check bool "the saved prompt reaches the curator" true
            (curator_refresh = Some Curator.Queued)
        | Ok Prompt_override_write.Moved -> fail "nobody else wrote this prompt"
        | Error (Prompt_override_write.Validation detail | Prompt_override_write.Persistence detail) ->
          fail detail);
      check int "the new prompt is asked about the four facts in 2N - 1" 13
        (List.length (asked ()));
      check int "they are set aside again" 4 (set_aside base_path)))
;;

(* A 503 on every request, which says nothing about the request. Nothing is
   set aside. Each tick asks the same batch once more; a commit asks only the
   new fact. *)
let test_silent_lane_waits_for_the_tick () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked = scene_server ~sw ~net ~clock (fun _ _ -> overloaded) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one"; "Fact two" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check string "the lane said nothing" "lane silent" (classification_end base_path);
      check bool "the tick wakes the owner" true (snapshot base_path).observation_retry;
      tick ~clock base_path;
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"reviewer" [ "Fact three" ]);
      check (list (list string)) "the batch once a pass, then the new fact alone"
        [ [ "Fact one"; "Fact two" ]; [ "Fact one"; "Fact two" ]; [ "Fact three" ] ]
        (asked ());
      check int "nothing is set aside" 0 (set_aside base_path)))
;;

(* A 503 makes both facts tick-only. A new write during the next search
   withdraws it. The commit that follows must neither spend the quiet
   turn nor put the unchanged Keeper back behind the same write. *)
let test_quiet_withdrawal_survives_commit () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let first = Atomic.make true and interrupt = Atomic.make false in
  let write () = commit_facts ~base_path ~keeper_id:"pilot" ["Harbor"] in
  let search subjects =
    if Atomic.exchange interrupt false then write ();
    search_answer (fun _ -> []) subjects
  in
  let server, asked = scene_server ~search ~sw ~net ~clock (fun _ body ->
    if Atomic.exchange first false then overloaded else answered body)
  in
  publish_lane base_path [server.base_url];
  (* Search needs a source outside the selected pair. This peer has
     already been assigned, so it is eligible without joining the batch. *)
  seed_peer ~base_path "Tide chart";
  write ();
  commit_facts ~base_path ~keeper_id:"gardener" ["Lilac"];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
  let original = [["Harbor"; "Lilac"]] in
  check (list (list string)) "both facts met a silent lane" original (asked ());
  Atomic.set interrupt true;
  tick ~clock base_path;
  check bool "the search saw the write" false (Atomic.get interrupt);
  check (list (list string)) "neither the stale search nor the commit made a decision" original (asked ());
  check bool "the two facts still need the tick" true (snapshot base_path).observation_retry;
  after_pass ~clock base_path (fun () ->
    commit_facts ~base_path ~keeper_id:"editor" ["Proof"]);
  check (list (list string)) "a new commit can ask its own fact" (original @ [["Proof"]]) (asked ());
  tick ~clock base_path;
  check (list (list string)) "first the untouched fact, then the fresh read of the retired one"
    (original @ [["Proof"]; ["Lilac"]; ["Harbor"]]) (asked ());
  check int "the existing peer and all three assignments" 4 (claim_count base_path);
  let log = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
      |> Result.map_error Log_store.error_to_string |> get in
  check int "only three new assignments were logged" 3 (List.length log.committed_changes);
  check bool "nothing left to retry" false (snapshot base_path).observation_retry
;;

(* A 400 narrows the first batch and both halves meet a 503. The tick asks
   each half as it is; the first batch is not asked again. *)
let test_narrowed_halves_wait_as_they_are () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked =
      scene_server ~sw ~net ~clock (fun claims _ ->
        if List.length claims = 4 then bad_request else overloaded)
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer"
      [ "Fact one"; "Fact two"; "Fact three"; "Fact four" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check string "a resting lane ends the pass" "lane silent" (classification_end base_path);
      tick ~clock base_path;
      check (list int)
        "the batch and its first half; the 503 rests the lane, so the pass and the tick ask nothing after it"
        [ 4; 2; 2 ]
        (List.map List.length (asked ()));
      check int "nothing is set aside" 0 (set_aside base_path)))
;;

(* A real refusal creates two places. Withdrawing the first half does
   not consume that place, and a commit alone may ask neither half. *)
let test_withdrawn_half_waits_its_turn () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let pending = [ "North pier"; "East dock"; "South jetty"; "West quay" ] in
  let write () = commit_facts ~base_path ~keeper_id:"pilot" pending in
  let first = Atomic.make true in
  let server, asked = scene_server ~order:Fun.id ~sw ~net ~clock (fun claims body ->
    if List.length claims = List.length pending then bad_request
    else (
      if Atomic.exchange first false then write ();
      answered body))
  in
  publish_lane base_path [ server.base_url ];
  write ();
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
  check (list int) "a commit cannot retry the withdrawn half or its sibling" [4; 2]
    (List.map List.length (asked ()));
  check int "no stale answer" 0 (claim_count base_path);
  check bool "the places are still waiting" true (snapshot base_path).observation_retry;
  tick ~clock base_path;
  (match asked () with
   | [full; interrupted; other; retry] ->
     check (list string) "the first half was interrupted" (List.take 2 full) interrupted;
     check (list string) "the unasked half receives the first turn" (List.drop 2 full) other;
     check (list string) "the interrupted half stays together" interrupted retry
   | _ -> fail "expected both original halves on the tick");
  check int "all decisions made it to the ledger" 4 (claim_count base_path);
  check int "no new refusal" 0 (set_aside base_path);
  let log = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
      |> Result.map_error Log_store.error_to_string |> get in
  check int "no duplicate publication" 4 (List.length log.committed_changes)
;;

(* The wide slot refuses and the other is unavailable. The next pass
   still has the same neighbor to compare with, but only the second
   slot's input budget can guide the request for that one fact. *)
let test_fact_waits_for_the_slot_that_did_not_refuse () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let peer = "Harbor lamp status yesterday" and fact = "Harbor lamp status today" in
    let busy = Atomic.make true in
    let refusing, refused = scene_server ~sw ~net ~clock (fun claims body ->
      if claims = [peer] then answered body else bad_request) in
    (* On the next tick the remaining slot sees both search and
       classification. Only the latter carries neighbors. *)
    let classifications = Atomic.make [] in
    let evidence () = List.rev_map snd (Atomic.get classifications) in
    let classify _ body =
      let open Yojson.Safe.Util in
      let input = classification_input (user_content body) in
      let row = input |> member "new_facts" |> to_list |> List.hd in
      let neighbors = List.length (to_list (member "neighbors" row)) in
      let receipt = neighbors, to_int (member "omitted_neighbors" row) in
      Atomic.set classifications ((input, receipt) :: Atomic.get classifications);
      if Atomic.get busy then overloaded
      else if neighbors > 0 then too_large
      else answered body
    in
    let waiting, waited = scene_server ~sw ~net ~clock classify in
    publish_lane base_path [ refusing.base_url; waiting.base_url ];
    commit_facts ~base_path ~keeper_id:"reviewer" [peer];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"writer" [fact]);
      (* Calibrate the fixture from the real rendered request. Without
         reserving output, even the narrow slot would keep the neighbor.
         Both targets are catalog-only, with no runtime observation. *)
      let full = match Atomic.get classifications with
        | [input, (1, 0)] ->
          (* Measure before a provider can append its schema instructions. *)
          let key = Prompt_names.workspace_memory_curator and variable = "workspace_memory_changes" in
          Prompt_registry.render_resolved_prompt_template ~required_variables:[variable]
            key (Prompt_registry.resolve_prompt key) [variable, Yojson.Safe.to_string input]
          |> Result.get_ok |> String.length
        | _ -> fail "expected one classification with the peer as evidence"
      in
      let wide = "wide" and narrow = "narrow" in
      let catalog = F.resolver_snapshot ~source:base_path
          ~context_windows:[wide, 2 * full; narrow, full]
          [{ F.id = wide; base_url = refusing.base_url }; { F.id = narrow; base_url = waiting.base_url }]
      in
      after_pass ~clock base_path (fun () ->
        ignore (F.publish_registry ~max_output_tokens:(Some (full / 2)) ~lane_id:curator_lane_id
          ~slot_ids:[wide; narrow] catalog));
      check (list (pair int int)) "the wide slot still admits the neighbor before its veto"
        [1, 0; 1, 0] (evidence ());
      check int "not set aside" 0 (set_aside base_path);
      tick ~clock base_path;
      check (list (list string)) "one refusal in each generation" [[peer]; [fact]; [fact]] (refused ());
      check (list (list string)) "the other slot is asked again" [[fact]; [fact]; [fact]] (waited ());
      check (list (pair int int)) "the busy retry is packed for the remaining slot"
        [1, 0; 1, 0; 0, 1] (evidence ());
      Atomic.set busy false;
      tick ~clock base_path;
      check (list (list string)) "the veto still holds" [[peer]; [fact]; [fact]] (refused ());
      check (list (pair int int)) "only the eligible input budget guides the retries"
        [1, 0; 1, 0; 0, 1; 0, 1] (evidence ());
      check int "the answer classifies the fact" 2 (claim_count base_path);
      check int "the optional neighbor did not cause a permanent refusal" 0 (set_aside base_path);
      match Curator.Status.read ~base_path with
      | Ok (Some { last_pass = Some pass; _ }) ->
        check int "only the committed omission counts" 1 pass.coverage.omitted_neighbors
      | Ok (Some { last_pass = None; _ } | None) | Error _ -> fail "no completed pass"))
;;

(* The answer to every request that holds one fact is not JSON. The other
   facts are classified in the same pass. That fact is not set aside, and each
   tick asks it alone once more. *)
let test_unusable_fact_is_asked_on_each_tick () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked =
      scene_server ~sw ~net ~clock (fun claims body ->
        if List.mem "Garbled fact" claims then not_json else answered body)
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one"; "Fact two"; "Garbled fact" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "the other facts are classified" 2 (claim_count base_path);
      check int "not set aside" 0 (set_aside base_path);
      check int "asked alone once" 1 (count_of [ "Garbled fact" ] (asked ()));
      tick ~clock base_path;
      check int "asked alone once more on the tick" 2 (count_of [ "Garbled fact" ] (asked ()))))
;;

(* An answer cut at the slot's output budget. *)
let length_cut_response =
  {|{"id":"curator-output-limit","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":"{}"},"finish_reason":"length"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
;;

let test_output_limit_narrows_classification_batch () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun _ body ->
           let payload = classification_response body in
           let decision_count =
             match member "decisions" payload with `List xs -> List.length xs | _ -> 0
           in
           if decision_count > 1 then `OK, length_cut_response
           else `OK, F.openai_response payload))
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one"; "Fact two"; "Fact three" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "all 3 facts survived output-limit narrowing" 3 (claim_count base_path)))
;;

(* A changed snapshot alone cannot tell the ledger whether a fact
   left by molt or by retraction. Let the store record an actual exit. *)
let retract_fixture ~base_path ~config ~keeper_id claim =
  let turns_dir = Workspace.keepers_runtime_dir config in
  let memory_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Masc_test_deps.start_turn_log ~keepers_dir:turns_dir ~keeper_name:keeper_id
    ~trace_id:"curator-test-fixture" ~closed_messages:0;
  let module Machine = Librarian_machine in
  let at = 1_700_000_010. in
  let place : Machine.place = { memory_dir; turns_dir; keeper_id } in
  let state = Machine.booted place ~at ~lane:None ~last_ask:0 (Machine.boot place ~at) in
  let id = Types.memory_id_of_claim claim in
  match Machine.write place state ~at ~by:Keeper ~trace:"curator-test-fixture"
          (Retract { id; reason = "obsolete" }) with
  | _, Written _ -> ()
  | _ -> fail "the fixture retraction did not commit"
;;

let test_explicit_conflict_is_published_once () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let answer ~linked _claims body =
      let json = classification_input (user_content body) in
      let ids = Yojson.Safe.Util.(member "new_facts" json |> to_list |> List.map (member "id")) in
      let choose id kind value =
        `Assoc [ "fact_id", id; "kind", `String kind; "value", value ]
      in
      match ids with
      | [ first; second ] ->
        let create id = choose id "create_conflict" (`String "The sources disagree on opening hours") in
        let other = if linked then choose second "join_new_conflict" first else create second in
        `OK, F.openai_response (`Assoc [ "decisions", `List [ other; create first ] ])
      | _ -> fail "the classifier did not receive both observations"
    in
    let wrong, first = scene_server ~sw ~net ~clock (answer ~linked:false) in
    let good, second = scene_server ~sw ~net ~clock (answer ~linked:true) in
    publish_lane base_path [ wrong.base_url; good.base_url ];
    commit_facts ~base_path ~keeper_id:"north" [ "The gate opens at nine" ];
    commit_facts ~base_path ~keeper_id:"south" [ "The gate opens at ten" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "the first slot answered once" 1 (List.length (first ()));
      check (list (list string)) "two unpaired creations advance the same batch" (first ()) (second ());
      let ledger = get (Ledger.load ~base_path) in
      let id = match Ledger.conflicts ledger with
        | [ id, _ ] -> id
        | _ -> fail "expected one conflict" in
      let report = Log_store.recover_file ~path:(Log_store.log_path ~base_path)
          |> Result.map_error Log_store.error_to_string |> get in
      let entries = List.map (fun (entry : Log_store.change_entry) ->
        let open Yojson.Safe.Util in
        check string "the log names the actual group" id (member "conflict_id" entry.payload |> to_string);
        let source = member "fact" entry.payload |> Ledger.fact_ref_of_json |> get in
        check bool "every logged source belongs to the persisted group" true
          (Ledger.disposition ledger source = Some (Ledger.Conflict_member id));
        member "kind" entry.payload |> to_string) report.committed_changes in
      check (list string) "creation precedes membership even when the answer arrived in reverse order"
        [ "conflict_created"; "conflict_joined" ] entries;
      check_outcomes "only the accepted conflict assignments count"
        ["conflict_created", None, 1; "conflict_joined", None, 1] (assignment_history base_path);
      check int "a rejected group never opened a transaction" 0 (List.length report.aborted_batches)))
;;

let test_startup_recovery_and_partial_member_survival () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let log_path = Log_store.log_path ~base_path in
    let crashed : Log_store.batch_header =
      { batch_id = "crashed-batch"
      ; author = "curator"
      ; started_at = "2026-10-14T09:00:00Z"
      ; expected_changes = 1
      }
    in
    Log_store.append_record ~path:log_path (Log_store.Prepared crashed)
    |> Result.map_error Log_store.error_to_string
    |> get;
    let server =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun _ body ->
           `OK, F.openai_response (classification_response ~shared_claim:true body)))
    in
    publish_lane base_path [ server.base_url ];
    let extra = "Dune builds the workspace" in
    commit_facts ~base_path ~keeper_id:"writer" [ "Build uses dune"; extra ];
    commit_facts ~base_path ~keeper_id:"reviewer" [ "Build uses dune" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      let log_report =
        Log_store.recover_file ~path:log_path
        |> Result.map_error Log_store.error_to_string
        |> get
      in
      check (list string) "startup aborted crashed incomplete batch" [ "crashed-batch" ]
        log_report.aborted_batches;
      check (list string) "no incomplete batches remain" []
        (List.map (fun (h : Log_store.batch_header) -> h.batch_id) log_report.incomplete_batches);
      let ledger = get (Ledger.load ~base_path) in
      check int "two keepers consolidated into 1 claim" 1 (List.length (Ledger.claims ledger));
      let claim_id = fst (List.hd (Ledger.claims ledger)) in
      check (option (pair int (list string))) "three facts from two Keepers" (Some (3, ["reviewer"; "writer"]))
        (Option.map (fun (p : Ledger.claim_provenance) -> p.support_count, p.supporting_keepers)
           (Ledger.claim_provenance ledger ~claim_id));
      let logged = List.map (fun (entry : Log_store.change_entry) ->
        let open Yojson.Safe.Util in
        let source = member "fact" entry.payload |> Ledger.fact_ref_of_json |> get in
        check bool "the logged source belongs to the saved claim" true
          (Ledger.disposition ledger source = Some (Ledger.Claim_member claim_id));
        check string "the event points to the same claim" ("claim:" ^ claim_id) entry.fact_id;
        check string "the payload has the persisted ID" claim_id (member "claim_id" entry.payload |> to_string);
        check string "all assignments carry the stage after joining"
          (Ledger.corroboration_stage_to_string Ledger.Consolidated)
          (member "stage" entry.payload |> to_string);
        member "kind" entry.payload |> to_string) log_report.committed_changes in
      check (list string) "the creator and the joins share the final group"
        ["claim_created"; "claim_joined"; "claim_joined"] logged;
      let at_commit = assignment_history base_path in
      check_outcomes "two Keepers and three decisions, including the creator"
        ["claim_created", Some "consolidated", 1; "claim_joined", Some "consolidated", 2] at_commit;
      let losses () =
        let report = Log_store.recover_file ~path:log_path |> Result.map_error Log_store.error_to_string |> get in
        List.filter (fun (entry : Log_store.change_entry) ->
          member "kind" entry.payload = `String "claim_shrank") report.committed_changes
      in
      let check_loss (entry : Log_store.change_entry) ~remaining ~gone ~reduced ~stage =
        let names key = member key entry.payload |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string in
        check string "the loss names the saved claim" ("claim:" ^ claim_id) entry.fact_id;
        check int "remaining facts" remaining (member "support_count" entry.payload |> Yojson.Safe.Util.to_int);
        check (list string) "only Keepers without any remaining support" gone (names "vanished_keepers");
        check (list string) "a lost fact with another still present" reduced (names "reduced_keepers");
        check string "the log uses the surviving group's stage" (Ledger.corroboration_stage_to_string stage)
          (member "stage" entry.payload |> Yojson.Safe.Util.to_string);
        (* This event must protect its own subjects even if no earlier
           assignment in the report names them. *)
        let visible reads_keeper =
          let isolated = { log_report with committed_changes = [entry]; last_committed_seq = entry.seq } in
          let shown = Log_store.for_reader ~reads_keeper isolated |> Result.map_error Log_store.error_to_string |> get in
          shown.last_committed_seq
        in
        check int "all affected Keepers are readable" entry.seq (visible (Fun.const true));
        List.iter (fun hidden ->
          check int "either kind of loss is withheld with its Keeper" 0
            (visible (fun name -> not (String.equal name hidden)))) (gone @ reduced)
      in
      let retract keeper_id claim =
        after_pass ~clock base_path (fun () ->
          retract_fixture ~base_path ~config ~keeper_id claim;
          ignore (Curator.request ~base_path))
      in
      retract "writer" extra;
      (match losses () with
       | [partial] -> check_loss partial ~remaining:2 ~gone:[] ~reduced:["writer"] ~stage:Ledger.Consolidated
       | _ -> fail "expected a single reduction");
      (* The reviewer now loses its last supporting fact. *)
      retract "reviewer" "Build uses dune";
      let ledger_after = get (Ledger.load ~base_path) in
      (match losses () with
       | [_; departed] -> check_loss departed ~remaining:1 ~gone:["reviewer"] ~reduced:[] ~stage:Ledger.Observed
       | _ -> fail "expected a partial reduction and then a departure");
      check int "shared claim survives with 1 remaining keeper" 1
        (List.length (Ledger.claims ledger_after));
      check bool "later loss does not recast a confirmed assignment" true
        (assignment_history base_path = at_commit);
      check (option int) "support_count shrinks to 1" (Some 1)
        (Option.map (fun (p : Ledger.claim_provenance) -> p.support_count)
           (Ledger.claim_provenance ledger_after ~claim_id))))
;;

let test_transient_retry_and_idle_barrier () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let fail_temporarily = ref true in
    let server =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun _ body ->
           if !fail_temporarily then
             `Service_unavailable, "{\"error\":{\"message\":\"overloaded\",\"type\":\"server_error\"}}"
           else `OK, F.openai_response (classification_response body)))
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Retry recovers after 503" ];
    Curator.start ~sw ~config;
    Fun.protect ~finally:(fun () -> Curator.For_testing.stop ~base_path) (fun () ->
      await_owner clock (fun () -> Curator.For_testing.is_idle ~base_path);
      let snap =
        match Curator.For_testing.snapshot ~base_path with
        | Some s -> s
        | None -> fail "curator owner missing"
      in
      check bool "transient outage queued observation_retry" true snap.observation_retry;
      fail_temporarily := false;
      tick ~clock base_path;
      check int "the retry classified the fact" 1 (claim_count base_path);
      let snap2 =
        match Curator.For_testing.snapshot ~base_path with
        | Some s -> s
        | None -> fail "curator owner missing after retry"
      in
      check bool "completed retry cleared observation_retry" false snap2.observation_retry;
      Curator.For_testing.stop ~base_path;
      check bool "stopped owner returns No_owner on request" true
        (Curator.request ~base_path = Curator.No_owner)))
;;

let test_vanished_refusal_is_forgotten () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let first = Atomic.make true in
    let server, asked = scene_server ~sw ~net ~clock (fun _ body ->
      if Atomic.exchange first false then bad_request else answered body) in
    publish_lane base_path [ server.base_url ];
    let commit = commit_facts ~base_path ~keeper_id:"writer" in
    commit [ "Fact one" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "the single fact was refused" 1 (set_aside base_path);
      after_pass ~clock base_path (fun () -> commit []);
      check string "the owner saw the removal" "nothing pending" (classification_end base_path);
      check_progress "an observed empty scope" (0, 0) (last_progress base_path);
      check int "the refusal no longer applies" 0 (set_aside base_path);
      after_pass ~clock base_path (fun () -> commit [ "Fact one" ]);
      check (list (list string)) "the same identity can return in the same lane"
        [ [ "Fact one" ]; [ "Fact one" ] ] (asked ());
      check int "the returned fact reached the ledger" 1 (claim_count base_path)))
;;

let prior_inventory status = member "last_pass" status |> member "inventory"

let check_causes label expected inventory =
  let open Yojson.Safe.Util in
  let cause row =
    check (list string) "only the cause and count, no Keeper or error detail"
      ["keepers"; "kind"] (keys row |> List.sort String.compare);
    member "kind" row |> to_string, member "keepers" row |> to_int
  in
  let sorted = List.sort Stdlib.compare in
  check (list (pair string int)) label (sorted expected)
    (member "causes" inventory |> to_list |> List.map cause |> sorted)
;;

(* Model silence and a failed inventory are separate reasons for a retry. *)
let last_inventory base_path =
  let open Yojson.Safe.Util in
  let status = operator_status base_path in
  check bool "a settled pass has no active inventory" true (member "current_inventory" status = `Null);
  let inventory = prior_inventory status in
  let gaps = match member "kind" inventory with
    | `String "collected" -> None
    | `String "partial" ->
      let n key = member key inventory |> to_int in
      Some (n "ordinary", n "source_bound", n "departures")
    | _ -> fail "expected an observed inventory"
  in
  gaps, (member "observation_retry" status |> to_bool)
;;

let inventory_check label = check (pair (option (triple int int int)) bool) label

let test_unreadable_is_not_removed () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let active = Atomic.make None in
    let server, asked = scene_server ~sw ~net ~clock (fun claims body ->
      if List.mem "Unchanged" claims then bad_request
      else (
        Atomic.set active (Some (operator_status base_path));
        answered body)) in
    publish_lane base_path [ server.base_url ];
    let keeper_id = "writer" in
    commit_facts ~base_path ~keeper_id [ "Unchanged" ];
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
    let files = Keeper_memory_source_current.path_for_keepers_dir ~keepers_dir ~keeper_id in
    let bytes = In_channel.with_open_bin path In_channel.input_all in
    let other claims =
      after_pass ~clock base_path (fun () -> commit_facts ~base_path ~keeper_id:"second" claims)
    in
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "one initial refusal" 1 (set_aside base_path);
      get (Fs_compat.save_file_atomic_strict path "{");
      other [];
      check int "empty readable inventory is inconclusive" 1 (set_aside base_path);
      inventory_check "unconfirmed snapshot and history with nothing pending"
        (Some (1, 0, 1), true) (last_inventory base_path);
      get (Fs_compat.save_file_atomic_strict files "{");
      other [ "Available" ];
      check int "partial inventory retains earlier evidence" 1 (set_aside base_path);
      check int "the healthy store still progresses" 1 (claim_count base_path);
      check bool "the readable work drained" true
        ((snapshot base_path).classification = Some Curator.Drained);
      inventory_check "one Keeper can have three gaps even when the batch drains"
        (Some (1, 1, 1), true) (last_inventory base_path);
      let during = match Atomic.get active with
        | Some status -> status
        | None -> fail "the healthy Keeper never reached the model"
      in
      let current = member "current_inventory" during in
      let bound row = member "source_bound" row |> Yojson.Safe.Util.to_int in
      check int "a model request still sees the previous pass" 0 (bound (prior_inventory during));
      check int "the new failure is already visible" 1 (bound current);
      check_causes "one affected Keeper even across three failed reads" ["snapshot_read_failed", 1] current;
      check bool "the captured observation moves to the previous pass on completion" true
        (current = prior_inventory (operator_status base_path));
      get (Fs_compat.save_file_atomic_strict path bytes);
      tick ~clock base_path;
      inventory_check "only the file-bound store is still unreadable"
        (Some (0, 1, 0), true) (last_inventory base_path);
      Sys.remove files;
      let saved = keepers_dir ^ ".saved" in
      Unix.rename keepers_dir saved;
      Fun.protect ~finally:(fun () -> Unix.rename saved keepers_dir) (fun () ->
        tick ~clock base_path;
        check int "losing the whole inventory cannot retire support" 1 (claim_count base_path);
        check bool "a failed read cannot establish an empty scope" true (last_progress base_path = `Null);
        check_read_failure ~base_path ~inventory:Curator.Not_collected);
      tick ~clock base_path;
      inventory_check "a missing file is a confirmed absence"
        (None, false) (last_inventory base_path);
      other [ "Available"; "Another" ];
      check int "the restored refusal was not retried" 1 (count_of [ "Unchanged" ] (asked ()));
      check int "the restored refusal still stands" 1 (set_aside base_path)))
;;

let test_departure_retry () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked = scene_server ~sw ~net ~clock (fun _ -> answered) in
    publish_lane base_path [ server.base_url ];
    let keeper_id = "departure" in
    let claim = "Published before the cut" in
    commit_facts ~base_path ~keeper_id [ claim ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "the fact supports one claim" 1 (claim_count base_path);
      inventory_check "standalone snapshots do not spin" (None, false) (last_inventory base_path);
      retract_fixture ~base_path ~config ~keeper_id claim;
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
      Unix.rename path (path ^ ".saved");
      Unix.mkdir path 0o700;
      after_pass ~clock base_path (fun () -> ignore (Curator.request ~base_path));
      check int "the read failure is not a departure" 1 (claim_count base_path);
      inventory_check "unreadable history alone needs a retry"
        (Some (0, 0, 1), true) (last_inventory base_path);
      check_causes "the current snapshot was readable" ["history_read_failed", 1]
        (prior_inventory (operator_status base_path));
      Unix.rmdir path;
      let partial content causes =
        get (Fs_compat.save_file_atomic_strict path content);
        tick ~clock base_path;
        check int "a partial journal cannot withdraw support" 1 (claim_count base_path);
        inventory_check "one unknown history despite several checks"
          (Some (0, 0, 1), true) (last_inventory base_path);
        check_causes "only observed gaps, one Keeper per cause" causes
          (prior_inventory (operator_status base_path))
      in
      partial "" ["history_head_unconfirmed", 1];
      partial "broken\nsecond broken entry\n"
        ["history_unreadable_entries", 1; "history_head_unconfirmed", 1];
      Unix.rename (path ^ ".saved") path;
      tick ~clock base_path;
      check int "the next tick sees the durable retraction" 0 (claim_count base_path);
      inventory_check "reconciliation cleared the retry and the warning"
        (None, false) (last_inventory base_path);
      check int "the classified claim was never resubmitted" 1 (count_of [ claim ] (asked ()))))
;;

let test_notification_can_request_reset () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, _ = scene_server ~sw ~net ~clock (fun _ -> answered) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Ready" ];
    let attempted = Atomic.make false and queued = Atomic.make false in
    let token =
      Mcp_subscriptions.register
        ~subscription_id:(`Int 2)
        ~filter:
          { Mcp_transport_protocol.tools_list_changed = false
          ; prompts_list_changed = false
          ; resources_list_changed = false
          ; resource_subscriptions = [ Mcp_server_eio_resource.world_memory_log_uri ]
          }
        ~send:(function
          | Mcp_subscriptions.Closing _ -> true
          | Mcp_subscriptions.Notification _ ->
            if claim_count base_path > 0 && not (Atomic.exchange attempted true)
               && Curator.For_testing.publication_available ~base_path
            then Atomic.set queued (Curator.request ~base_path = Curator.Queued);
            true)
    in
    Fun.protect ~finally:(fun () -> Mcp_subscriptions.unregister token) (fun () ->
      run_scene ~sw ~clock ~base_path ~config (fun () ->
        check bool "the recorded answer is announced" true (Atomic.get attempted);
        check bool "subscriber can reenter without the publication lock" true (Atomic.get queued))))
;;

(* The older singleton has a veto on the first slot. The second slot
   alone is unavailable to it. The later pair can still use the first. *)
let test_rest_is_local ?(soft = false) ~stated () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let ready = Atomic.make false in
    let first, calls =
      scene_server ~sw ~net ~clock (fun claims body ->
        match claims with
        | [ _; _ ] -> if Atomic.get ready then answered body else overloaded
        | _ -> bad_request)
    in
    let second, waits = scene_server ~sw ~net ~clock (fun _ _ -> overloaded) in
    let candidate =
      Runtime_candidate_backpressure.create_candidate
        ~binding:(Http_binding_unavailable "curator-b")
    in
    let observation : Runtime_exact_output_registry.runtime_observation =
      { candidate
      ; quota_scope = Runtime_quota_window.scope_of_credential ~provider_id:"curator-b" None
      ; window = None }
    in
    let first_scope = Runtime_quota_window.scope_of_credential ~provider_id:"curator-a" None in
    let runtime_observations =
      let second = [ "candidate-1", observation ] in
      if soft then
        let first : Runtime_exact_output_registry.runtime_observation =
          { candidate =
              Runtime_candidate_backpressure.create_candidate
                ~binding:(Http_binding_unavailable "curator-a")
          ; quota_scope = first_scope
          ; window = None }
        in
        ("candidate-0", first) :: second
      else second
    in
    publish_lane ~runtime_observations base_path [ first.base_url; second.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "One"; "Two"; "Three" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check (list int) "two places survive the first pass"
        [ 3; 1; 2 ] (List.map List.length (calls ()));
      let before = List.length (waits ()) in
      Atomic.set ready true;
      if stated then
        Runtime_candidate_backpressure.note_rate_limit ~candidate ~retry_after:(Some 3600.);
      if soft then (
        Runtime_quota_window.note_observed_exhausted
          ~scope:first_scope ~source:Runtime_quota_window.Payment_refused;
        match Runtime_quota_window.rest ~scope:first_scope ~now:(Unix.gettimeofday ()) with
        | Some (Observed_until _) -> ()
        | Some (Reset_stated _) | None -> fail "the first account should be resting softly");
      tick ~clock base_path;
      check int "only a callable slot can receive the isolated request"
        (if stated then before else before + 1) (List.length (waits ()));
      check (list int) "the singleton's veto does not stall its sibling"
        [ 3; 1; 2; 2 ] (List.map List.length (calls ()));
      check int "the pair reached the ledger" 2 (claim_count base_path);
      check bool "the singleton still waits" true (snapshot base_path).observation_retry))
;;

let test_starter_cancelled () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked = scene_server ~sw ~net ~clock (fun _ -> answered) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Queued during startup" ];
    let path = Log_store.log_path ~base_path in
    let unwrap x = get (Result.map_error Log_store.error_to_string x) in
    let interrupted =
      unwrap
        (Log_store.prepare_batch ~path ~author:"curator"
           ~started_at:"2026-10-14T09:00:00Z" ~expected_changes:1)
    in
    (* The caller can disappear while path resolution is off-domain. Even
       if admission has already happened, the switch still owns a drain. *)
    Eio.Fiber.first (fun () -> Curator.start ~sw ~config) (fun () -> ());
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check (list string) "the admitted owner recovered the log"
        [ interrupted.header.batch_id ]
        (unwrap (Log_store.recover_file ~path)).aborted_batches;
      check int "only one drain" 1 (List.length (asked ()));
      check int "queued classification finished" 1 (claim_count base_path)))
;;

let test_second_start_leaves_live_batch () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, _ = scene_server ~sw ~net ~clock (fun _ -> answered) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Existing" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      let path = Log_store.log_path ~base_path in
      let unwrap x = get (Result.map_error Log_store.error_to_string x) in
      let live =
        unwrap
          (Log_store.prepare_batch ~path ~author:"curator"
             ~started_at:"2026-10-14T09:00:00Z" ~expected_changes:1)
      in
      Curator.start ~sw ~config;
      let report = unwrap (Log_store.recover_file ~path) in
      check (list string) "the second start performs no recovery"
        [ live.header.batch_id ]
        (List.map (fun (h : Log_store.batch_header) -> h.batch_id) report.incomplete_batches)))
;;

let test_reconcile_without_lane () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let server, asked = scene_server ~sw ~net ~clock (fun _ _ -> bad_request) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "one refusal" 1 (set_aside base_path);
      publish_lane ~lane_id:Librarian_memory_lane.lane_id base_path [ server.base_url ];
      await_owner clock (fun () -> Curator.For_testing.is_idle ~base_path);
      after_pass ~clock base_path (fun () ->
        commit_facts ~base_path ~keeper_id:"writer" [ "Replacement" ]);
      check string "no curator slot" "not asked" (classification_end base_path);
      check int "removed while the lane was unavailable" 0 (set_aside base_path);
      check int "no calls on the other lane" 1 (List.length (asked ()))))
;;

(* Reset after the provider received a request but before it can return a
   valid response. The new generation refuses. An old answer must never
   appear in the ledger. *)
let test_late_classification () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let first = Atomic.make true in
    let server, asked = scene_server ~sw ~net ~clock (fun _ body ->
      if Atomic.exchange first false then (
        check bool "queued" true (Curator.request ~base_path = Curator.Queued);
        answered body)
      else bad_request) in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Fact one" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "no old classification" 0 (claim_count base_path);
      check int "one new question" 2 (List.length (asked ()));
      check int "only the current refusal survives" 1 (set_aside base_path)))
;;

let test_reset_mid_split () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let singles = Atomic.make 0 in
    let server, asked = scene_server ~sw ~net ~clock (fun claims body ->
      match claims with
      | [ _ ] ->
        (match Atomic.fetch_and_add singles 1 with
         | 0 ->
           check_progress "a failed batch confirmed nothing" (2, 0)
             (member "current_progress" (operator_status base_path));
           answered body
         | 1 ->
           check_progress "only the first half was recorded" (2, 1)
             (member "current_progress" (operator_status base_path));
           check bool "reset after first commit" true (Curator.request ~base_path = Curator.Queued);
           answered body
         | _ ->
           let status = operator_status base_path in
           check_progress "a withdrawn pass retains the first half" (2, 1)
             (status |> member "last_pass" |> member "progress");
           check_progress "retry reads just the unconfirmed subject" (1, 0)
             (member "current_progress" status);
           bad_request)
      | _ -> bad_request)
    in
    publish_lane base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "One"; "Two" ];
    run_scene ~sw ~clock ~base_path ~config (fun () ->
      check int "only the first answer reached the ledger" 1 (claim_count base_path);
      check int "the new generation recorded the refusal" 1 (set_aside base_path);
      check_progress "a refusal does not inherit the first confirmation" (1, 0) (last_progress base_path);
      check_history "reset and refusal keep just the recorded half"
        (1, 1, Some 1) (assignment_history base_path);
      match asked () with
      | [ [ _; _ ]; [ first ]; [ second ]; [ last ] ] ->
        check bool "the first fact never returned" true (first <> second);
        check string "only uncommitted work returned" second last
      | _ -> fail "expected one split and one retry after reset"))
;;

(* A valid model answer is not yet a durable assignment. Make the log
   unavailable only after the request has reached the provider. *)
let test_recording_failure () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let path = Log_store.log_path ~base_path in
  let block = Atomic.make true in
  let server, _ = scene_server ~sw ~net ~clock (fun _ body ->
    if Atomic.exchange block false then Fs_compat.mkdir_p path;
    answered body)
  in
  publish_lane base_path [server.base_url];
  commit_facts ~base_path ~keeper_id:"writer" ["Accepted but not saved"];
  run_scene ~sw ~clock ~base_path ~config @@ fun () ->
  (match (snapshot base_path).classification with
   | Some (Curator.Host_failed (Recording, _)) -> ()
   | _ -> fail "expected the log to block publication");
  check_progress "accepted but not confirmed" (1, 0) (last_progress base_path);
  check_history "failure has no receipt" (0, 0, None) (assignment_history base_path);
  check_outcomes "a failed append cannot publish decisions" [] (assignment_history base_path);
  check int "no assignment without log preparation" 0 (claim_count base_path);
  Unix.rmdir path;
  tick ~clock base_path;
  check_progress "only the recovered publication counts" (1, 1) (last_progress base_path);
  check_history "one successful retry" (1, 1, Some 1) (assignment_history base_path);
  check_outcomes "the retry counts once" ["claim_created", Some "observed", 1]
    (assignment_history base_path);
  check int "the ledger received the retry" 1 (claim_count base_path);
  let report = Log_store.recover_file ~path |> Result.map_error Log_store.error_to_string |> get in
  check int "only one logged assignment" 1 (List.length report.committed_changes)
;;

let test_assignment_history () =
  with_fixture @@ fun ~sw ~net ~clock ~base_path ~config ->
  let server, _ = scene_server ~sw ~net ~clock (fun _ -> answered) in
  publish_lane base_path [server.base_url];
  commit_facts ~base_path ~keeper_id:"writer" ["First"];
  let path = Log_store.log_path ~base_path in
  let run_owner body =
    Eio.Switch.run (fun sw -> run_scene ~sw ~clock ~base_path ~config body)
  in
  run_owner (fun () ->
    let first = assignment_history base_path in
    check_history "first publication" (1, 1, Some 1) first;
    let since = member "since" first |> Yojson.Safe.Util.to_string in
    after_pass ~clock base_path (fun () ->
      commit_facts ~base_path ~keeper_id:"reviewer" ["Second"; "Third"]);
    let history = assignment_history base_path in
    check_history "one decision each across two publications" (3, 2, Some 2) history;
    check_outcomes "three distinct claims, each with a single Keeper"
      ["claim_created", Some "observed", 3] history;
    check string "the same owner" since (member "since" history |> Yojson.Safe.Util.to_string);
    let commits = Fs_compat.load_file path |> String.split_on_char '\n'
      |> List.filter (fun line -> line <> "")
      |> List.filter_map (fun line ->
        match Log_store.record_of_json_line line |> Result.map_error Log_store.error_to_string |> get with
        | Log_store.Committed { committed_at; _ } -> Some committed_at
        | Prepared _ | Change _ | Aborted _ -> None)
    in
    (match commits with
     | [_; committed_at] ->
       check string "the actual committed timestamp" committed_at
         (history |> member "latest" |> member "committed_at" |> Yojson.Safe.Util.to_string)
     | _ -> fail "expected two assignment commits");
    (* An empty snapshot alone is not a retraction. The Librarian must
       publish the reason why this supporting fact left its store. *)
    let before = Ledger.to_json (get (Ledger.load ~base_path)) in
    let held = path ^ ".saved" in
    Unix.rename path held;
    Unix.mkdir path 0o700;
    Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename held path) (fun () ->
      after_pass ~clock base_path (fun () ->
        retract_fixture ~base_path ~config ~keeper_id:"writer" "First";
        ignore (Curator.request ~base_path));
      (match (snapshot base_path).classification with
       | Some (Curator.Host_failed (Reading, _)) -> ()
       | _ -> fail "reconciliation must report the unavailable log");
      check bool "reconciliation will run on the next tick" true
        (snapshot base_path).observation_retry;
      check bool "log preparation failed before any retraction was saved" true
        (Yojson.Safe.equal before (Ledger.to_json (get (Ledger.load ~base_path))));
      check bool "failure leaves the assignment receipt alone" true
        (history = assignment_history base_path));
    tick ~clock base_path;
    check_progress "reconciliation alone" (0, 0) (last_progress base_path);
    check int "a claim was removed" 2 (claim_count base_path);
    after_pass ~clock base_path (fun () -> ignore (Curator.request ~base_path));
    let report = Log_store.recover_file ~path |> Result.map_error Log_store.error_to_string |> get in
    check int "no retraction left open" 0 (List.length report.incomplete_batches);
    (match report.committed_changes with
     | [_; _; _; last] ->
       check string "the fourth change is the retraction" "claim_retracted"
         (last.payload |> member "kind" |> Yojson.Safe.Util.to_string)
     | _ -> fail "expected exactly three assignments and one retraction");
    check bool "a removal leaves the last assignment in place" true
      (history = assignment_history base_path));
  run_owner (fun () ->
    check int "prior claims remain" 2 (claim_count base_path);
    let work = work_history base_path in
    check_walk work "search" (0, 0, 0);
    check_walk work "classify" (0, 0, 0);
    check_history "a new owner starts without replay" (0, 0, None) (assignment_history base_path);
    check_outcomes "the new owner has no assignments" [] (assignment_history base_path))
;;

(* A join alone says nothing about how many Keepers support the group. *)
let test_assignment_support () =
  let exercise ~file =
    with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
      let answer _ body =
        if file then `OK, F.openai_response (classification_response ~shared_claim:true body)
        else
          let input = classification_input (user_content body) in
          let row fact kind value =
            `Assoc ["fact_id", member "id" fact; "kind", `String kind; "value", value]
          in
          match member "new_facts" input with
          | `List [first; second; third] ->
            `OK, F.openai_response (`Assoc ["decisions", `List [
              row first "create_claim" (`String "The bridge is open");
              row second "join_new_claim" (member "id" first);
              row third "exclude" (`String "Not about the bridge")]])
          | _ -> fail "expected three facts from one Keeper"
      in
      let server, asked = scene_server ~sw ~net ~clock answer in
      publish_lane base_path [server.base_url];
      commit_facts ~base_path ~keeper_id:"observer"
        (if file then ["The bridge is open"]
         else ["The bridge is open"; "The bridge is passable"; "Another observation"]);
      if file then commit_file ~base_path ~config ~keeper_id:"archivist" 1. "Bridge access reopened";
      run_scene ~sw ~clock ~base_path ~config (fun () ->
        check int "one classification" 1 (List.length (asked ()));
        let expected =
          if file then ["claim_created", Some "crystallized", 1; "claim_joined", Some "crystallized", 1]
          else ["claim_created", Some "observed", 1; "claim_joined", Some "observed", 1;
                "fact_excluded", None, 1]
        in
        let history = assignment_history base_path in
        check_outcomes "support uses the final typed groups" expected history;
        check int "a second Keeper adds support but a second fact alone does not"
          (if file then 1 else 0) (member "join_support_gains" history |> Yojson.Safe.Util.to_int);
        check int "the assignments concern one claim" 1 (claim_count base_path)))
  in
  exercise ~file:false;
  exercise ~file:true
;;

(* The Librarian's Memory lane is another reader's table (#53982). With only
   that lane declared, the first pass finds no curator lane and ends without a
   request. *)
let test_librarian_memory_lane_starts_no_curator_call () =
  with_fixture (fun ~sw ~net ~clock ~base_path ~config ->
    let requests = ref 0 in
    let server =
      F.start_server ~sw ~net ~clock
        (F.Reply_with (fun _ body ->
           incr requests;
           `OK, F.openai_response (classification_response body)))
    in
    publish_lane ~lane_id:Librarian_memory_lane.lane_id base_path [ server.base_url ];
    commit_facts ~base_path ~keeper_id:"writer" [ "Only the Librarian's Memory lane is declared" ];
    Curator.start ~sw ~config;
    Fun.protect ~finally:(fun () -> Curator.For_testing.stop ~base_path) (fun () ->
      await_owner clock (fun () -> Curator.For_testing.is_idle ~base_path);
      check int "no request reaches the Librarian lane's slot" 0 !requests;
      let snap =
        match Curator.For_testing.snapshot ~base_path with
        | Some s -> s
        | None -> fail "curator owner missing"
      in
      check bool "an undeclared curator lane queues no retry" false snap.observation_retry))
;;

let () =
  run
    "workspace_memory_curator_lane"
    [ ( "standalone"
      , [ test_case
            "in-process curation updates the ledger, the two-phase log and the MCP resources"
            `Quick
            test_in_process_pipeline_and_mcp_resources
        ; test_case
            "a size refusal narrows the batch and the kept size holds the next one"
            `Quick
            test_capacity_refusal_bisects_batch
        ; test_case "Exact describes only the current search or assignment selection"
            `Quick test_exact_selection_after_split
        ; test_case "withdrawn frames leave the next source its turn" `Quick
            test_withdrawn_frames_take_turns
        ; test_case
            "a refusal with no size narrows the batch and keeps no size"
            `Quick
            test_unsized_refusal_keeps_no_size
        ; test_case
            "a fact refused alone is set aside and the others are classified"
            `Quick
            test_refused_fact_is_set_aside
        ; test_case
            "every request refused takes 2N - 1 requests and starting over asks again"
            `Quick
            test_every_request_refused
        ; test_case
            "a silent lane waits for the tick and a commit asks only the new fact"
            `Quick
            test_silent_lane_waits_for_the_tick
        ; test_case "a quiet selection can be withdrawn across later commits"
            `Quick test_quiet_withdrawal_survives_commit
        ; test_case
            "narrowed halves that met a silent lane are asked as they are"
            `Quick
            test_narrowed_halves_wait_as_they_are
        ; test_case "withdrawal gives the next half a turn on the tick"
            `Quick test_withdrawn_half_waits_its_turn
        ; test_case
            "a fact waits for the slot that did not refuse it"
            `Quick
            test_fact_waits_for_the_slot_that_did_not_refuse
        ; test_case
            "a fact whose answer is never JSON is asked again on each tick"
            `Quick
            test_unusable_fact_is_asked_on_each_tick
        ; test_case
            "an answer cut at the output budget narrows the classification batch"
            `Quick
            test_output_limit_narrows_classification_batch
        ; test_case "a search across languages feeds a split classification" `Quick
            test_cross_language_search_before_classification
        ; test_case "only a measured token excess can set aside a large subject" `Quick
            (test_singleton_admission ~unavailable:false)
        ; test_case "a lost measurement keeps the large subject for the tick" `Quick
            (test_singleton_admission ~unavailable:true)
        ; test_case "preflight retains the ranked evidence prefix without replaying a 413" `Quick
            (test_evidence_preflight `Fits)
        ; test_case "the bare subject exceeds the measured limit too" `Quick
            (test_evidence_preflight `Refused)
        ; test_case "losing a shorter measurement does not turn the previous one into a veto" `Quick
            (test_evidence_preflight `Lost)
        ; test_case "a second slot can admit a prefix when the full prompt got a 503" `Quick
            (test_evidence_preflight `Busy)
        ; test_case "removing the subject during a shorter measurement stops dispatch" `Quick
            (test_evidence_preflight `Removed)
        ; test_case "withdrawing the reader during a shorter measurement stops dispatch" `Quick
            (test_evidence_preflight `Revoked)
        ; test_case "search reset, refusal and recovery leave classification independent" `Quick
            test_search_reset_and_retry
        ; test_case "a fallback carries the planning receipts only for the affected subjects" `Quick
            test_failed_search_receipts
        ; test_case "a write without a retention proof retires the old search" `Quick
            (test_search_loses_its_subject Keeper_memory_commit_notifications.Ordinary)
        ; test_case "a file-bound write retires the old search with its own reason" `Quick
            (test_search_loses_its_subject Keeper_memory_commit_notifications.Source_bound)
        ; test_case "another replacement leaves the surviving search alone" `Quick
            (test_replaced_subject `Search)
        ; test_case "a changed store need not lose a subject to release the other search" `Quick
            (test_replaced_subject `Same_subject)
        ; test_case "a withdrawn assignment gives surviving subjects a fresh search" `Quick
            (test_replaced_subject `Classification)
        ; test_case "a replacement retrieved as evidence still guards the answer" `Quick
            (test_replaced_subject `Neighbor)
        ; test_case "only the connected writes after a verified read can retire its sources" `Quick
            test_collection_overlap
        ; test_case "append, touch and independent replacements preserve pending inputs" `Quick
            (test_ordinary_commits `Continuous)
        ; test_case "a partial history requires an open writer and a covered suffix" `Quick
            test_partial_history_basis
        ; test_case "an unreadable archive keeps confirmed current facts across unrelated writes" `Quick
            (test_ordinary_commits ~archive_gap:true `Continuous)
        ; test_case "an unreadable archive cannot hide a retraction and restoration" `Quick
            (test_ordinary_commits ~archive_gap:true `Restored)
        ; test_case "retracting another claim of a ranked Keeper keeps the answer" `Quick
            (test_evidence_departure `Unrelated)
        ; test_case "retracting the retrieved claim withdraws the answer" `Quick
            (test_evidence_departure `Shown)
        ; test_case "losing the other side of a quoted conflict withdraws the answer" `Quick
            (test_evidence_departure `Conflict)
        ; test_case "touching a current source cannot vouch for a past conflict member" `Quick
            (test_evidence_departure `Past_member)
        ; test_case "the same touch preserves a conflict with every member still current" `Quick
            (test_evidence_departure `Current_members)
        ; test_case "one retraction can affect both retrieved evidence and conflict membership" `Quick
            (test_evidence_departure `Both)
        ; test_case "only search terms survive a neighbor withdrawal" `Quick
            (test_search_after_withdrawal `Verified)
        ; test_case "the last source from a peer can leave without changing read access" `Quick
            (test_search_after_withdrawal `Last_source)
        ; test_case "revoking the departed owner's access discards the expansion before retrieval" `Quick
            (test_search_after_withdrawal `Revoked)
        ; test_case "same words after an unverified notice require another search" `Quick
            (test_search_after_withdrawal `Unverified)
        ; test_case "a snapshot without departures cannot carry a search across reads" `Quick
            (test_search_after_withdrawal `Archive_gap)
        ; test_case "an invalid expansion retries with the fresh inventory" `Quick
            (test_search_after_withdrawal `Invalid)
        ; test_case "a returning original interrupts only its own chain of previous claims" `Quick
            (test_previous_claims `Original)
        ; test_case "a returning intermediate redirects the earlier claim to that version" `Quick
            (test_previous_claims `Intermediate)
        ; test_case "an unverified path cannot protect a retained subject's previous claims" `Quick
            test_restored_predecessor
        ; test_case "a merged branch without a prior claim does not withdraw the answer" `Quick
            (test_previous_claims `Unlinked)
        ; test_case "every contributor to a single prior claim retains its own path" `Quick
            (test_previous_claims `Contributing)
        ; test_case "a removed then restored fact still withdraws the search" `Quick
            (test_ordinary_commits `Restored)
        ; test_case "a molt checkpoint preserves an unrelated classification" `Quick
            (test_molt_during_classification ~remove_subject:false)
        ; test_case "a molt checkpoint still withdraws the removed subject" `Quick
            (test_molt_during_classification ~remove_subject:true)
        ; test_case "a commit with the expected revision but a different basis withdraws" `Quick
            (test_ordinary_commits `Gap)
        ; test_case "a recovery without confirmation withdraws even for an observed revision" `Quick
            (test_ordinary_commits `Recovery)
        ; test_case "a lane replacement during search withdraws the old plan" `Quick
            test_search_lane_replaced
        ; test_case "the observer can follow an outstanding request and its completion" `Quick
            test_curator_observer
        ; test_case "stale classification and search leave the client queue before capacity returns" `Quick
            test_withdraw_waiting_requests
        ; test_case "operator rights gate both requests and are checked again on revocation" `Quick
            test_operator_scope_for_both_steps
        ; test_case "a Keeper who left the inventory still has its prior permission checked" `Quick
            test_recheck_absent_reader
        ; test_case "a conflict needs explicit members before publication" `Quick
            test_explicit_conflict_is_published_once
        ; test_case
            "startup log recovery aborts incomplete batches and preserves partial-member survival"
            `Quick
            test_startup_recovery_and_partial_member_survival
        ; test_case
            "transient provider failure retries via observation maintenance and stop clears owner"
            `Quick
            test_transient_retry_and_idle_barrier
        ; test_case "vanished refusal is forgotten" `Quick test_vanished_refusal_is_forgotten
        ; test_case "reconcile without lane" `Quick test_reconcile_without_lane
        ; test_case "a history-only failure is retried" `Quick test_departure_retry
        ; test_case "partial reads keep refusal evidence" `Quick test_unreadable_is_not_removed
        ; test_case "duplicate start preserves a live batch" `Quick test_second_start_leaves_live_batch
        ; test_case "owner survives starter cancellation" `Quick test_starter_cancelled
        ; test_case "one slot's 503 does not stall a sibling" `Quick (test_rest_is_local ~stated:false)
        ; test_case "one slot's Retry-After preserves siblings" `Quick (test_rest_is_local ~stated:true)
        ; test_case "an undated rest leaves a vetoed slot callable for its sibling" `Quick
            (test_rest_is_local ~soft:true ~stated:true)
        ; test_case "an answer is announced outside the publication lock" `Quick
            test_notification_can_request_reset
        ; test_case "late classification" `Quick test_late_classification
        ; test_case "reset during the second half" `Quick test_reset_mid_split
        ; test_case "a valid answer only counts after publication" `Quick test_recording_failure
        ; test_case "assignment history survives a blocked retraction until owner restart" `Quick
            test_assignment_history
        ; test_case "a join can keep one Keeper or include another Keeper's file" `Quick
            test_assignment_support
        ; test_case
            "the Librarian's Memory lane alone starts no curator request"
            `Quick
            test_librarian_memory_lane_starts_no_curator_call
        ] )
    ]
