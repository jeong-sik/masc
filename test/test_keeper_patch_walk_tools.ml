(** The lookups of a patch walk. Every answer the host Keeper's Gate can give is decided in one
    place, an ask runs on the walk's declaration without an approval row or a
    Keeper tool-call log row, and a Gate that cannot answer refuses only that
    call. A look opens only the sites the walk names, and the call record keeps
    nothing of the page. The Gate is the real one, on a workspace in a temporary
    directory; the search engine and the browser are stand-ins. No network. *)

open Alcotest
open Masc

module Laws = Patch_walk_laws
module Tools = Keeper_patch_walk_tools
module Gate = Keeper_gate
module Look = Keeper_patch_walk_look

let host_name = "walk-host"

let with_temp_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

(* A stand-in search that counts its calls. *)
let counting_search () =
  let calls = ref 0 in
  let search ~tool_name ~start_time (_ : Yojson.Safe.t) =
    incr calls;
    Tool_misc_web_fetch.ready
      ~source_urls:[ "https://docs.example.com/guide" ]
      (Tool_result.make_ok ~tool_name ~start_time ~data:(`String "RESULTS") ())
  in
  calls, search
;;

let site name =
  match Url_host.of_name name with
  | Ok host -> host
  | Error detail -> failf "site %S refused: %s" name detail
;;

let context ?(browse = fun (_ : string) -> fail "no page is opened here") ~base_path ~record () =
  { Tools.workspace_base = base_path; host = host_name; keeper_always_allow = false
  ; sites = [ site "docs.example.com" ]; browse; record_tool_call = record }
;;

let query = `Assoc [ "query", `String "weather" ]

(* Every answer the Gate can give is decided in one place. *)
let test_every_gate_answer_is_decided () =
  let decided standing =
    match Tools.decide standing with
    | Tools.Run (Tools.Gate_allowed _) -> "gate_allowed"
    | Tools.Run (Tools.Walk_declaration _) -> "walk_declaration"
    | Tools.Run Tools.Named_sites -> "named_sites"
    | Tools.Refuse (_ : Gate.unavailable_reason) -> "refuse"
  in
  let runs_as expected standing = check string expected expected (decided standing) in
  runs_as "gate_allowed" (Gate.Would_allow Gate.Workspace_always_allow);
  runs_as "gate_allowed" (Gate.Would_allow Gate.Keeper_always_allow);
  List.iter (fun reason -> runs_as "walk_declaration" (Gate.Would_ask reason))
    [ Gate.Human_requested; Gate.Judge_requested; Gate.Auto_judge_unavailable "judge down";
      Gate.Mode_state_invalid "unreadable"; Gate.Already_asked;
      Gate.Cable_handover Keeper_approval_queue_rules_types.Patches_unread ];
  runs_as "refuse"
    (Gate.Would_be_unavailable
       (Gate.Queue_storage_unavailable
          { Keeper_approval_queue_result.path = "/nowhere"; reason = "unwritable" }));
  runs_as "refuse" (Gate.Would_be_unavailable (Gate.Approval_grant_consumption_in_progress "a-1"))
;;

(* A Manual workspace would ask a person. The walk's declaration stands for
   that approval: the search runs, no approval row waits under the host, and
   the Keeper tool-call log gets nothing. The call goes to the caller. *)
let test_an_ask_runs_without_an_approval_or_a_keeper_log () =
  with_temp_dir "patch-walk-gate-ask-" (fun base_path ->
    Eio_main.run (fun _env ->
      Keeper_tool_call_log.init ~base_path ();
      let config = Workspace.default_config base_path in
      (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Manual with
       | Ok (_ : Keeper_gate_mode.change) -> ()
       | Error detail -> fail detail);
      let recorded = ref [] in
      let calls, search = counting_search () in
      let result =
        Tools.For_testing.handler ~web_search:search
          (context ~base_path ~record:(fun call -> recorded := call :: !recorded) ())
          Laws.Web_search query
      in
      check bool "the search ran" true (Tool_result.is_success result);
      check int "the engine was asked once" 1 !calls;
      (match !recorded with
       | [ { Tools.tool = Laws.Web_search; input; decision = Tools.Run (Tools.Walk_declaration Gate.Human_requested); result = _; sources } ] ->
         check bool "the call records what the model sent" true (Yojson.Safe.equal input query);
         check (list string) "and the sites its rows came from" [ "docs.example.com" ] sources
       | _ -> fail "expected one call that ran on the walk's declaration");
      (match Keeper_approval_queue.pending_count_for_keeper_in_workspace ~base_path ~keeper_name:host_name with
       | Ok count -> check int "no approval waits under the host" 0 count
       | Error error -> fail (Keeper_approval_queue_result.storage_error_to_string error));
      (match Keeper_tool_call_log.current_log_path () with
       | Some path -> check bool "the Keeper tool-call log gets no row" false (Sys.file_exists path)
       | None -> fail "the tool-call log store was not initialized")))
;;

(* A Gate that allows by itself runs the search under that authority. *)
let test_an_allow_runs_under_the_gates_authority () =
  with_temp_dir "patch-walk-gate-allow-" (fun base_path ->
    Eio_main.run (fun _env ->
      let config = Workspace.default_config base_path in
      (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Always_allow with
       | Ok (_ : Keeper_gate_mode.change) -> ()
       | Error detail -> fail detail);
      let recorded = ref [] in
      let calls, search = counting_search () in
      ignore
        (Tools.For_testing.handler ~web_search:search
           (context ~base_path ~record:(fun call -> recorded := call :: !recorded) ())
           Laws.Web_search query);
      check int "the engine was asked once" 1 !calls;
      match !recorded with
      | [ { Tools.decision = Tools.Run (Tools.Gate_allowed Gate.Workspace_always_allow); _ } ] -> ()
      | _ -> fail "expected one call the workspace mode allowed"))
;;

(* A Gate that cannot answer refuses that call before any effect. The tool
   answers with a failure instead of raising, so the walk goes on, and the
   next call is asked again. *)
let test_an_unavailable_gate_refuses_only_that_call () =
  with_temp_dir "patch-walk-gate-refuse-" (fun base_path ->
    Eio_main.run (fun _env ->
      let recorded = ref [] in
      let record call = recorded := call :: !recorded in
      let calls, search = counting_search () in
      (* An empty base path has no canonical form, so the Gate cannot
         answer. *)
      let refused =
        Tools.For_testing.handler ~web_search:search (context ~base_path:"" ~record ())
          Laws.Web_search query
      in
      check bool "the refused call failed" false (Tool_result.is_success refused);
      check bool "as a dependency that was not there" true
        (Tool_result.failure_class refused = Some Tool_result.Dependency_unavailable);
      check int "the engine was not asked" 0 !calls;
      (match !recorded with
       | [ { Tools.decision = Tools.Refuse (_ : Gate.unavailable_reason); _ } ] -> ()
       | _ -> fail "expected one refused call");
      let config = Workspace.default_config base_path in
      (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Always_allow with
       | Ok (_ : Keeper_gate_mode.change) -> ()
       | Error detail -> fail detail);
      let next = Tools.For_testing.handler ~web_search:search (context ~base_path ~record ()) Laws.Web_search query in
      check bool "the next call runs" true (Tool_result.is_success next);
      check int "two calls recorded" 2 (List.length !recorded)))
;;

let page ?(still_loading = false) url =
  Look.Page { url; title = "Start"; text = "PAGE TEXT"; truncated = false; still_loading }
;;

(* The call a look at [address] leaves, what the model got, and the addresses
   the browser was sent to. *)
let looked ?(browse = fun url -> Ok (page url)) address =
  let opened = ref [] and recorded = ref [] in
  let browse url =
    opened := url :: !opened;
    browse url
  in
  let result =
    Tools.For_testing.handler
      ~web_search:(fun ~tool_name:_ ~start_time:_ (_ : Yojson.Safe.t) -> fail "a look searches nothing")
      (context ~browse ~base_path:"" ~record:(fun call -> recorded := call :: !recorded) ())
      Laws.Browser_look
      (`Assoc [ "url", `String address ])
  in
  match !recorded with
  | [ ({ Tools.tool = Laws.Browser_look; decision = Tools.Run Tools.Named_sites; _ } as call) ] ->
    call, result, List.rev !opened
  | _ -> fail "expected one recorded look"
;;

(* What the model got, what the record keeps, and what was opened. *)
let look_at ?browse address =
  let call, result, opened = looked ?browse address in
  result, Yojson.Safe.to_string (Tools.call_to_yojson ~at:0. call), opened
;;

let holds text part = Astring.String.is_infix ~affix:part text

(* A page of a site the walk names reaches the model whole. The record says
   where it was and nothing that was on it. *)
let test_a_look_shows_the_page_and_records_only_where_it_was () =
  let result, record, opened = look_at "https://docs.example.com/start" in
  check bool "the model gets the page" true (holds (Tool_result.message result) "PAGE TEXT");
  check (list string) "the page was opened" [ "https://docs.example.com/start" ] opened;
  check bool "the record says where" true (holds record "https://docs.example.com/start");
  check bool "the record keeps no text" false (holds record "PAGE TEXT")
;;

(* A page can hold its connection open for good, so what arrived is shown, and
   the model is told that more may follow. *)
let test_a_look_says_the_page_was_still_loading () =
  let told still_loading =
    let result, (_ : string), (_ : string list) =
      look_at ~browse:(fun url -> Ok (page ~still_loading url)) "https://docs.example.com/start"
    in
    let told = Tool_result.message result in
    check bool "the model gets what arrived" true (holds told "PAGE TEXT");
    holds told "documentLoading"
  in
  check bool "a page still arriving" true (told true);
  check bool "a page that arrived" false (told false)
;;

(* The browser says so only of a page still arriving. What it says in another
   way is not taken for a page that arrived. *)
let test_the_answer_of_the_browser_says_whether_the_page_arrived () =
  let read loading =
    Look.For_testing.page_of_data
      (`Assoc
         ([ "url", `String "https://docs.example.com/start"
          ; "title", `String "Start"
          ; "text", `String "PAGE TEXT"
          ; "truncated", `Bool false
          ]
          @ loading))
  in
  let still_loading loading =
    match read loading with
    | Ok (Look.Page page) -> Some page.still_loading
    | Ok (Look.Elsewhere _) | Error (Look.No_browser _ | Look.Not_loaded _) -> None
  in
  check (option bool) "it says the page is still arriving" (Some true)
    (still_loading [ "documentLoading", `Bool true ]);
  check (option bool) "it says nothing" (Some false) (still_loading []);
  check (option bool) "it says something else" None
    (still_loading [ "documentLoading", `String "true" ])
;;

(* An address is compared before anything is sent. *)
let test_a_look_opens_only_the_sites_the_walk_names () =
  List.iter
    (fun address ->
       let result, (_ : string), opened = look_at address in
       check bool (address ^ " is refused") true
         (Tool_result.failure_class result = Some Tool_result.Workflow_rejection);
       check (list string) (address ^ " is not opened") [] opened)
    [ "https://example.com/start"
    ; "https://docs.example.com.other.test/"
    ; "https://docs.example.com@other.test/"
    ; "https://other.test/?u=https://docs.example.com/"
    ; "file:///etc/hosts"
    ; "docs.example.com/start"
    ];
  let result, (_ : string), (_ : string list) = look_at "https://DOCS.example.com./start" in
  check bool "a name written another way is the same site" true (Tool_result.is_success result)
;;

(* A page can lead on to another site by itself. The browser stops it there and
   says the host. A page that was read at another site all the same is not shown
   either, and of its address only the host is told: a sign-in writes codes into
   the rest. *)
let test_a_page_that_left_the_sites_is_not_shown () =
  List.iter
    (fun landing ->
       let result, record, (_ : string list) =
         look_at ~browse:(fun (_ : string) -> Ok landing) "https://docs.example.com/out"
       in
       let told = Tool_result.message result in
       check bool "the look failed" false (Tool_result.is_success result);
       check bool "nothing of the page is given" false (holds told "PAGE TEXT");
       List.iter
         (fun (reader, text) ->
            check bool (reader ^ " learns where it went") true (holds text "other.test");
            check bool (reader ^ " gets no code") false (holds text "SECRET"))
         [ "the model", told; "the record", record ])
    [ Look.Elsewhere (site "other.test"); page "https://other.test/login?code=SECRET" ]
;;

(* The record says which page it was. What a query or a fragment holds can be a
   code, so neither the address asked for nor the one reached keeps it. *)
let test_the_record_keeps_no_query () =
  let browse (_ : string) = Ok (page "https://docs.example.com/home?session=SECRET#SECRET") in
  let (_ : Tool_result.result), record, opened =
    look_at ~browse "https://docs.example.com/enter?code=SECRET"
  in
  check (list string) "the browser gets the whole address"
    [ "https://docs.example.com/enter?code=SECRET" ] opened;
  check bool "the page asked for" true (holds record "https://docs.example.com/enter");
  check bool "the page reached" true (holds record "https://docs.example.com/home");
  check bool "no code" false (holds record "SECRET")
;;

(* A browser that could not load a page shows one of its own. *)
let test_a_page_of_the_browser_itself_is_no_other_site () =
  let browse (_ : string) = Ok (page "chrome-error://chromewebdata/") in
  let result, (_ : string), (_ : string list) =
    look_at ~browse "https://docs.example.com/start"
  in
  check bool "it did not load" true
    (Tool_result.failure_class result = Some Tool_result.Runtime_failure)
;;

(* A walk whose browser is away goes on, and can say that it did not look. *)
let test_a_look_without_a_page_says_so () =
  let ended failure =
    let result, record, (_ : string list) =
      look_at ~browse:(fun (_ : string) -> Error failure) "https://docs.example.com/start"
    in
    Tool_result.failure_class result, holds record "DETAIL"
  in
  check bool "a browser that is away" true
    (ended (Look.No_browser "DETAIL") = (Some Tool_result.Dependency_unavailable, false));
  check bool "a page that did not load" true
    (ended (Look.Not_loaded "DETAIL") = (Some Tool_result.Runtime_failure, false))
;;

(* The Keeper that gets the answer is told whose text the walk had read. *)
let test_a_look_names_the_site_it_showed () =
  let sources ?browse address =
    let call, (_ : Tool_result.result), (_ : string list) = looked ?browse address in
    call.Tools.sources
  in
  let start = "https://docs.example.com/start" in
  check (list string) "the site of the page" [ "docs.example.com" ] (sources start);
  check (list string) "a page that was not shown gives none" []
    (sources ~browse:(fun (_ : string) -> Ok (page "https://other.test/login")) start)
;;

let () =
  run "keeper_patch_walk_tools"
    [ ( "gate"
      , [ test_case "every Gate answer is decided" `Quick test_every_gate_answer_is_decided
        ; test_case "an ask runs without an approval or a Keeper log" `Quick
            test_an_ask_runs_without_an_approval_or_a_keeper_log
        ; test_case "an allow runs under the Gate's authority" `Quick
            test_an_allow_runs_under_the_gates_authority
        ; test_case "an unavailable Gate refuses only that call" `Quick
            test_an_unavailable_gate_refuses_only_that_call
        ] )
    ; ( "look"
      , [ test_case "a look shows the page and records only where it was" `Quick
            test_a_look_shows_the_page_and_records_only_where_it_was
        ; test_case "a page still loading is told" `Quick
            test_a_look_says_the_page_was_still_loading
        ; test_case "the answer of the browser says whether the page arrived" `Quick
            test_the_answer_of_the_browser_says_whether_the_page_arrived
        ; test_case "a look opens only the sites the walk names" `Quick
            test_a_look_opens_only_the_sites_the_walk_names
        ; test_case "a page that left the sites is not shown" `Quick
            test_a_page_that_left_the_sites_is_not_shown
        ; test_case "the record keeps no query" `Quick test_the_record_keeps_no_query
        ; test_case "a page of the browser itself is no other site" `Quick
            test_a_page_of_the_browser_itself_is_no_other_site
        ; test_case "a look without a page says so" `Quick test_a_look_without_a_page_says_so
        ; test_case "a look names the site it showed" `Quick test_a_look_names_the_site_it_showed
        ] )
    ]
;;
