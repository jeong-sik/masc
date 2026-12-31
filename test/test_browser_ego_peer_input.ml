open Alcotest
open Test_browser_ego_peer_fixture

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Lane = Browser_lane

(* Opening, moving and closing act only on pages an agent opened in the
   space; a refusal the script makes before acting is before any effect, and
   anything after the run started that is not answered is unknown. *)
let test_effects_answer_what_happened () =
  let asked = ref [] in
  let reply = ref (fun (_ : sent) -> fail "no reply set") in
  let listing = ref tabs in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with "tabs.list" -> answered !listing | _ -> !reply sent) in
  let mail = tab_number peer "T9" in
  let last () = List.hd !asked in
  let runs () = List.length !asked in
  let opened_page label = answered (obj ["label",str label;"error",`Null;
    "tab",obj ["url",str "https://slack.com/";"title",str "Slack";"active",`Bool true];"downloads",`List []]) in
  reply := (fun _ -> opened_page "p4");
  (match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://slack.com/";reach=Lane.Action.Anywhere})) with
   | Ok receipt -> check string "the new tab" {|{"inputReadiness":"command_settled","tabId":4,"action":"open_tab","created":true,"url":"https://slack.com/","title":"Slack","active":true}|}
       (Yojson.Safe.to_string receipt)
   | Error _ -> fail "open_tab failed");
  check string "the url reaches the script" "https://slack.com/" (text (field "url" (last ()).args));
  check (float 0.) "open_tab uses the SDK-owned runner" 0. (last ()).window_s;
  (* A page that is kept to some hosts and leads to another one is an answer: the host, and nothing of the page. *)
  reply := (fun _ -> answered (obj ["label",str "p6";"error",str "page.goto failed: net::ERR_BLOCKED_BY_CLIENT";"left",str "login.test";
    "tab",obj ["url",str "https://login.test/?code=SECRET";"title",str "";"active",`Bool true];"downloads",`List []]));
  (match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://slack.com/";reach=Lane.Action.Only_hosts ["slack.com"]})) with
   | Ok receipt -> check string "where the page wanted to go" {|{"inputReadiness":"command_settled","tabId":6,"action":"open_tab","created":true,"leftFor":"login.test"}|}
       (Yojson.Safe.to_string receipt)
   | Error _ -> fail "a page that was stopped on its way has an answer");
  check string "the hosts reach the script" {|["slack.com"]|} (Yojson.Safe.to_string (field "hosts" (last ()).args));
  reply := (fun _ -> answered (obj ["refused",str "the page budget is reached";
    "targetsBefore",`List [str "T1"];"targetsAfter",`List [str "T1"]]));
  check string "a page ego would not create" "before effect"
    (failure_kind (dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://slack.com/";reach=Lane.Action.Anywhere}))));
  reply := (fun _ -> answered (obj ["label",str "p5";"error",str "page.goto failed: net::ERR_NAME_NOT_RESOLVED";
    "tab",obj ["url",str "https://nowhere.test/";"title",str "";"active",`Bool true];"downloads",`List []]));
  (match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://nowhere.test/";reach=Lane.Action.Anywhere})) with
   | Error (Live.Partial_failure {tab_id; receipt; message}) ->
     check int "the created tab" 5 tab_id;
     check string "its receipt" {|{"inputReadiness":"command_settled","tabId":5,"action":"open_tab","created":true}|} (Yojson.Safe.to_string receipt);
     check bool "says not to open another" true (String_util.contains_substring message "Do not open another tab")
   | other -> failf "a failed load after creation was %s" (failure_kind other));
  reply := (fun _ -> Error Peer.Timed_out);
  (match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://slack.com/";reach=Lane.Action.Anywhere})) with
   | Error (Live.Outcome_unknown detail | Live.Observed_failure {disposition=Live.Uncertain;message=detail;_}) ->
     check bool "says to list tabs first" true (String_util.contains_substring detail "list this connection's tabs")
   | other -> failf "a stopped open was %s" (failure_kind other));
  let before = runs () in
  check string "a javascript: URL" "before effect"
    (failure_kind (dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="javascript:alert(1)";reach=Lane.Action.Anywhere}))));
  check string "the operator's tab" "before effect"
    (failure_kind (dispatch peer Live.Page_goto (obj ["tabId",`Int mail;"url",str "https://slack.com/"])));
  check string "a move without a tab" "before effect"
    (failure_kind (dispatch peer Live.Page_goto (obj ["url",str "https://slack.com/"])));
  check int "none of those ran a script" before (runs ());
  reply := (fun _ -> refused "the SDK refused native navigation before acting");
  check string "a native navigation refusal remains before-effect" "before effect"
    (failure_kind (dispatch peer Live.Page_goto (obj ["tabId",`Int 2;"url",str "https://slack.com/"])));
  reply := (fun _ -> answered (obj ["error",`Null;"tab",obj ["url",str "https://slack.com/c";"title",str "Channel"];"downloads",`List []]));
  (match dispatch peer Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://slack.com/c"]) with
   | Ok receipt -> check string "the move" {|{"inputReadiness":"command_settled","tabId":1,"action":"goto","url":"https://slack.com/c","title":"Channel"}|}
       (Yojson.Safe.to_string receipt)
   | Error _ -> fail "goto failed");
  check (float 0.) "goto uses the SDK-owned runner" 0. (last ()).window_s;
  (match dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Reload})) with
   | Ok _ -> () | Error _ -> fail "reload failed");
  check (float 0.) "reload uses the SDK-owned runner" 0. (last ()).window_s;
  reply := (fun _ -> answered (obj ["error",str "page.goto failed: net::ERR_UNSAFE_PORT";
    "tab",obj ["url",str "http://127.0.0.1:9/";"title",str "127.0.0.1"];"downloads",`List []]));
  (match dispatch peer Live.Page_goto (obj ["tabId",`Int 1;"url",str "http://127.0.0.1:9/"]) with
   | Error (Live.Partial_failure {tab_id; receipt; _}) ->
     check int "the moved tab" 1 tab_id;
     check string "where it is now" {|{"inputReadiness":"command_settled","tabId":1,"action":"goto","url":"http://127.0.0.1:9/","title":"127.0.0.1"}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "a failed load was %s" (failure_kind other));
  reply := (fun _ -> failed "Target closed");
  check string "an error the frame caught" "unknown"
    (failure_kind (dispatch peer Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://slack.com/"])));
  reply := (fun _ -> failed "Target closed");
  check string "a close that may have happened" "unknown"
    (failure_kind (dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=2;interaction=Lane.Action.Close_tab}))));
  reply := (fun _ -> answered (obj ["closed",`Bool true]));
  (match dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=2;interaction=Lane.Action.Close_tab})) with
   | Ok receipt -> check string "the close" {|{"inputReadiness":"command_settled","tabId":2,"action":"close_tab","closed":true}|} (Yojson.Safe.to_string receipt)
   | Error _ -> fail "close failed");
  listing := `List (List.filter (fun row -> field "label" row <> str "p2") (Yojson.Safe.Util.to_list tabs));
  let before = runs () in
  check string "a closed tab is gone" "browser tab is no longer present"
    (before_effect "a closed tab" (dispatch peer Live.Page_read (obj ["tabId",`Int 2])));
  check int "and its read only looked for it in the listing" (before + 1) (runs ());
  check string "which is what ran last" "tabs.list" (last ()).step

(* Input finds its target and checks the page with the page scripts the BiDi
   connection runs; then ego moves the mouse or presses the keys. *)
let test_input_acts_through_the_shared_page_scripts () =
  let asked = ref [] in
  let reply = ref (fun (_ : sent) -> fail "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with "tabs.list" -> answered tabs | _ -> !reply sent) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let runs () = List.length !asked in
  let steps_since before =
    List.rev_map (fun (sent : sent) -> sent.step) (List.filteri (fun index _ -> index < runs () - before) !asked) in
  let last () = List.hd !asked in
  let interact action = dispatch peer Live.Page_interact (interact_args action) in
  let by_step answers = reply := (fun sent -> match List.assoc_opt sent.step answers with
    | Some answer -> answer sent
    | None -> failf "unexpected step %s" sent.step) in
  (* A click: its target is found, and the run that finds it takes five seconds. *)
  by_step ["page.target",(fun _ -> clock := !clock +. 5.; answered resolved); "page.pointer",(fun _ -> input_answer ())];
  let before = runs () in
  (match interact (Lane.Click_node {document_id="d1";node_id="send"}) with
   | Ok receipt -> check string "the click"
       {|{"inputReadiness":"command_settled","tabId":1,"action":"click","urlBefore":"https://app.slack.com/","url":"https://app.slack.com/","title":"Slack","scrollX":0,"scrollY":0}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "the click was %s" (failure_kind other));
  check (list string) "found, then clicked" ["page.target";"page.pointer"] (steps_since before);
  let pointer = last () and target = List.nth !asked 1 in
  check (pair int int) "at the target's point, in CSS pixels" (200, 300) (to_int (field "x" pointer.args), to_int (field "y" pointer.args));
  check string "with the primary button" "left" (text (field "button" pointer.args));
  check int "once" 1 (to_int (field "count" pointer.args));
  check string "on the page by its label" "p1" (text (field "label" pointer.args));
  check string "the guard checks the point that was found" "click_at"
    (text (field "action" (Yojson.Safe.from_string (text (field "input" pointer.args)))));
  check bool "within input's window" true (target.window_s < Lane.default_timeout_sec);
  check (float 1e-9) "the click's two runs share that window" (target.window_s -. 5.) pointer.window_s;
  (* Refused before any input. *)
  by_step ["page.target",(fun _ -> answered (in_page (obj ["interactionFailure",obj ["message",str "element_not_found"]])))];
  let before = runs () in
  check string "a target the page does not have" "element_not_found" (before_effect "a missing target" (interact (Lane.Click_node {document_id="d1";node_id="gone"})));
  check (list string) "sends no input" ["page.target"] (steps_since before);
  by_step ["page.target",(fun _ -> answered resolved);"page.pointer",(fun _ -> refused "observed_viewport_changed")];
  check string "a page that moved since it was observed" "observed_viewport_changed"
    (before_effect "a moved page" (interact (Lane.Click_node {document_id="d1";node_id="send"})));
  (* After the input was sent. *)
  by_step ["page.target",(fun _ -> answered resolved);"page.pointer",(fun _ -> input_answer ~error:(str "Target closed") ~sdk:`Null ())];
  (match interact (Lane.Click_node {document_id="d1";node_id="send"}) with
   | Error (Live.Outcome_unknown detail | Live.Observed_failure {disposition=Live.Uncertain;message=detail;_}) -> check bool "says to read the tab" true (String_util.contains_substring detail "read tab 1")
   | other -> failf "a failed click was %s" (failure_kind other));
  by_step ["page.target",(fun _ -> answered resolved);"page.pointer",(fun _ -> Error Peer.Timed_out)];
  check string "a stopped click" "unknown" (failure_kind (interact (Lane.Click_node {document_id="d1";node_id="send"})));
  (* The other pointer gestures. *)
  by_step ["page.target",(fun _ -> answered resolved);"page.pointer",(fun _ -> input_answer ())];
  let gesture name action =
    (match interact action with Ok _ -> () | other -> failf "%s was %s" name (failure_kind other));
    (last ()).args in
  check bool "a hover presses nothing" true (field "button" (gesture "a hover" (Lane.Hover (Lane.Scene_node {document_id="d1";node_id="menu"}))) = `Null);
  check int "a double click clicks twice" 2 (to_int (field "count" (gesture "a double click" (Lane.Double_click (Lane.Scene_node {document_id="d1";node_id="row"})))));
  let point = {Lane.Pointer.x=0.5;y=0.25} in
  let before = runs () in
  let right = gesture "a right click" (Lane.Click_at {point;viewport;button=Lane.Pointer.Secondary}) in
  check (list string) "a point needs no target" ["page.pointer"] (steps_since before);
  check string "with the secondary button" "right" (text (field "button" right));
  check (pair int int) "at that point" (400, 150) (to_int (field "x" right), to_int (field "y" right));
  let wheel = gesture "a wheel" (Lane.Scroll_at {point;viewport;x=0;y=120}) in
  check (pair int int) "the wheel's delta" (0, 120) (to_int (field "dx" wheel), to_int (field "dy" wheel));
  (* ego shows who acts and what beside its cursor. *)
  check string "an input with no actor is the agent's" "MASC · agent · scroll_at" (text (field "cursor" wheel));
  (match dispatch peer ~actor:"keeper/fixture-peer" Live.Page_interact (interact_args (Lane.Click_at {point;viewport;button=Lane.Pointer.Primary})) with
   | Ok _ -> check string "an input names its actor" "MASC · keeper/fixture-peer · click_at" (text (field "cursor" (last ()).args))
   | other -> failf "a click with an actor was %s" (failure_kind other));
  (* Keys. *)
  by_step ["page.keyboard",(fun _ -> input_answer ())];
  let keys action = text (field "keys" (gesture "keys" action)) in
  let chord ~key ~modifiers = match Lane.Keyboard.of_wire ~key ~modifiers with Ok chord -> chord | Error detail -> fail detail in
  check string "a chord in ego's spelling" "Control+Shift+a"
    (keys (Lane.Press_key {document_id="d1";key=chord ~key:"a" ~modifiers:["Control";"Shift"]}));
  check string "a named key" "Enter" (keys (Lane.Press_key {document_id="d1";key=chord ~key:"Enter" ~modifiers:[]}));
  (* The DOM edits. *)
  by_step ["page.input",(fun _ -> dom_answer (obj ["action",str "fill";"url",str observed_url;"title",str "Slack"]))];
  let fill = Lane.Fill_node {target={document_id="d1";node_id="message"};text="hi"} in
  (match interact fill with
   | Ok receipt -> check string "the fill" {|{"inputReadiness":"command_settled","tabId":1,"action":"fill","url":"https://app.slack.com/","title":"Slack"}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "the fill was %s" (failure_kind other));
  let refusal ~started = dom_answer (obj ["interactionFailure",obj ["message",str "element_not_found";"effectStarted",`Bool started]]) in
  by_step ["page.input",(fun _ -> refusal ~started:false)];
  check string "a refusal the script made first" "element_not_found" (before_effect "a refused fill" (interact fill));
  by_step ["page.input",(fun _ -> refusal ~started:true)];
  check string "a failure after the edit started" "unknown" (failure_kind (interact fill));
  (* Refused before any run. *)
  let mail = tab_number peer "T9" in
  let before = runs () in
  check string "the operator's tab" "before effect"
    (failure_kind (dispatch peer Live.Page_interact (interact_args ~tab_id:mail (Lane.Click_node {document_id="d1";node_id="send"}))));
  check string "control characters" "before effect" (failure_kind (interact (Lane.Type_text {document_id="d1";text="a\nb"})));
  check string "a key ego cannot press" "before effect"
    (failure_kind (interact (Lane.Press_key {document_id="d1";key=chord ~key:"é" ~modifiers:["Control"]})));
  List.iter (fun action ->
    check bool (Lane.interaction_verb action ^ " is not served") true
      (String_util.contains_substring (before_effect "an input ego does not serve" (interact action)) "not served by an ego connection"))
    [];
  check int "none of those ran a script" before (runs ())

(* Selector requests must reach ego unchanged, without a MASC target/DOM run.
   The SDK owns matching, scrolling and selection; native errors are uncertain. *)
let test_selector_input_uses_ego_sdk () =
  let asked = ref [] and native_error = ref `Null in
  let peer = opened (fun sent ->
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.target_input" ->
      asked := sent :: !asked;
      let receipt = if field "action" sent.args = str "select_option" then
          obj ["selectedValues",`List [str "b"]] else obj [] in
      answered (obj ["urlBefore",str observed_url;"receipt",receipt;"error",!native_error;
        "tab",obj ["url",str observed_url;"title",str "Slack"]])
    | other -> failf "selector input invoked its own adapter: %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let selector = "loc=role:button[name=\"Send\"]" in
  let actions = [Lane.Click selector; Lane.Fill {selector;text="hello"};
    Lane.Hover (Lane.Selector selector); Lane.Double_click (Lane.Selector selector);
    Lane.Select_option {selector;selection=Lane.Single_option "b"};
    Lane.Select_option {selector;selection=Lane.Multiple_options ["a";"b"]}] in
  List.iter (fun action ->
    match dispatch peer Live.Page_interact (interact_args action) with
    | Ok receipt ->
      let sent = List.hd !asked in
      check string "SDK locator is unchanged" selector (text (field "target" sent.args));
      check string "explicit result identifies the locator" selector (text (field "selector" receipt));
      (match action with
       | Lane.Select_option _ -> check bool "selection is returned" true (field "selectedValues" receipt = `List [str "b"])
       | Lane.Activate_tab | Lane.Click _ | Lane.Fill _ | Lane.Set_viewport _
       | Lane.Double_click _ | Lane.Double_click_at _ | Lane.Type_text _ | Lane.Press_key _
       | Lane.Scroll _ | Lane.Hover _ | Lane.Drag_to _ | Lane.Hover_at _ | Lane.Tap_at _
       | Lane.Swipe _ | Lane.Click_at _ | Lane.Scroll_at _ | Lane.Follow_link _
       | Lane.Click_node _ | Lane.Fill_node _ | Lane.Click_target _ | Lane.Fill_target _
       | Lane.Hover_target _ | Lane.Double_click_target _ -> ())
    | other -> failf "native selector was %s" (failure_kind other)) actions;
  check int "one native run per input" (List.length actions) (List.length !asked);
  let drag = Lane.Drag_to {source="@12";destination="loc=css:#destination"} in
  (match dispatch peer Live.Page_interact (interact_args drag) with
   | Ok receipt ->
     let sent=List.hd !asked in
     check string "native drag uses the SDK" "drag_to" (text (field "action" sent.args));
     check string "native drag source unchanged" "@12" (text (field "target" sent.args));
     check string "native drag destination unchanged" "loc=css:#destination" (text (field "destination" sent.args));
     check string "native drag receipt action" "drag_to" (text (field "action" receipt))
   | other -> failf "native drag was %s" (failure_kind other));
  native_error := str "native input reply lost";
  let before = List.length !asked in
  check string "a native failure is uncertain" "unknown"
    (failure_kind (dispatch peer Live.Page_interact (interact_args (Lane.Click selector))));
  check int "no automatic replay" (before + 1) (List.length !asked)

let test_a_selector_drag_with_a_lost_receipt_stays_pending () =
  let module Input=Masc.Browser_ego_input in
  let lose_receipt=ref false in
  let peer=opened (fun sent ->
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.target_input" ->
      if !lose_receipt then Error (Peer.Unobserved "original receipt lost")
      else answered (obj ["urlBefore",str observed_url;"receipt",obj [];"error",`Null;
        "tab",obj ["url",str observed_url;"title",str "Slack"]])
    | other -> failf "a selector drag must not run %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let supported=Lane.Drag_to {source="#source";destination="#destination"} in
  check string "selector drag uses native observed dragAndDrop" "served"
    (failure_kind (dispatch peer Live.Page_interact (interact_args supported)));
  lose_receipt:=true;
  check string "a supported input with a lost receipt remains unknown" "unknown"
    (failure_kind (Peer.dispatch ~command_id:"original-supported-drag" peer ~verb:Live.Page_interact (interact_args supported)));
  (match Peer.input_status peer with
   | Input.Uncertain value -> check string "original command retained" "original-supported-drag" value.command_id
   | Ready _ -> fail "lost native receipt did not retain pending input")

let test_invalid_workflow_is_refused_before_any_step () =
  let calls=ref 0 in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.native_workflow" -> incr calls;Error (Peer.Unobserved "original supported input result lost")
    | other -> failf "workflow preflight must not run %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let args steps=obj ["tabId",`Int 1;"expectedUrl",str observed_url;"maxChars",`Int 1000;"steps",`List steps] in
  let fill=obj ["method",str "fill";"selector",str "#editor";"text",str "earlier effect"] in
  let click=obj ["method",str "click";"selector",str "#send"] in
  let unavailable=args [fill;obj ["method",str "keyboard.type";"text",str "raw";"unexpected",`Bool true];click] in
  let refuse readiness=
    let before= !calls in
    let message=before_effect "whole workflow admission" (dispatch peer Live.Page_native_workflow unavailable) in
    check bool "refusal identifies the malformed later raw step" true
      (contains message "step[1]" && contains message "keyboard.type" && contains message "unexpected");
    check int "even the first fill is never dispatched" before !calls;
    check bool "preflight never changes existing input readiness" true (Peer.input_status peer=readiness) in
  refuse (Peer.input_status peer);
  check string "supported original click can still become uncertain" "unknown"
    (failure_kind (dispatch peer Live.Page_native_workflow (args [click])));
  check int "one supported command entered native execution" 1 !calls;
  refuse (Peer.input_status peer)

(* Generate private captures with the actual fixed producer and the shared
   documented-native transport stand-in. The Peer must bind the captures to
   its own freshly recorded intent; no test fabricates a release receipt. *)
let raw_capture sent mode =
  let directory=capture_directory () in
  let arguments=Filename.concat directory "arguments.json"
  and producer=Filename.concat directory "producer.js"
  and results=Filename.concat directory "captures.json" in
  Yojson.Safe.to_file arguments (obj ["source",field "expectedSourcePage" sent.args;
    "binding",field "nativeInputWindows" sent.args]);
  Out_channel.with_open_bin producer (fun channel->output_string channel Masc.Browser_ego_raw_type.script);
  let pid=Unix.create_process "node" [|"node";"test_browser_ego_raw_type.cjs";arguments;producer;results|]
    Unix.stdin Unix.stdout Unix.stderr in
  let _,status=Unix.waitpid [] pid in
  (match status with Unix.WEXITED 0->()
   | WEXITED _|WSIGNALED _|WSTOPPED _->fail "fixed native producer stand-in failed");
  let cases=Yojson.Safe.from_file results |> Yojson.Safe.Util.to_list in
  match List.find_opt (fun row->field "mode" row=str mode) cases with
  | Some row->field "capture" row
  | None->fail "native producer case is absent"

let public_input_result = function
  | Ok receipt -> "",receipt
  | Error (Live.Observed_failure {message;receipt;_}|Live.Partial_failure {message;receipt;_}) -> message,receipt
  | Error (Live.Before_effect message|Live.Outcome_unknown message) -> message,`Null

let private_native_data_stays_private result =
  let message,receipt=public_input_result result in
  let public=message ^ Yojson.Safe.to_string receipt in
  List.iter (fun private_value->check bool (private_value ^ " is not public") false (contains public private_value))
    ["PRIVATE_NATIVE_HEADER_SENTINEL";"nativeInputWindow";"bindingName";"worldName";"nonce";"intervalEvents"]

let test_raw_type_settles_only_its_exact_native_window () =
  let module Input=Masc.Browser_ego_input in
  List.iter (fun (mode,served,settled)->
    let raw_calls=ref 0 and next_calls=ref 0 and bound=ref None in
    let peer=opened (fun sent->match sent.step with
      | "tabs.list"->answered tabs
      | "page.native_type"->
        incr raw_calls;
        check (float 0.) "raw execution uses the native runner" 0. sent.window_s;
        let source=field "expectedSourcePage" sent.args in
        check bool "source binds full observed native identity" true
          (source=obj ["spaceId",`Int 51;"label",str "p1";"targetId",str "T1";"openedBy",str "agent"]);
        let guarded=field "input" sent.args |> text |> Yojson.Safe.from_string in
        check string "ordinary input retains expected URL" observed_url (text (field "expectedUrl" guarded));
        check string "ordinary input retains observed document" "d1" (text (field "documentId" guarded));
        check bool "ordinary guard remains the fixed deep active-element guard" true
          (contains (text (field "guard" sent.args)) "shadowRoot"
           && contains (text (field "guard" sent.args)) "documentId");
        (match !bound with
         | Some peer->(match Peer.input_status peer with
           | Input.Uncertain pending->
             check string "native producer uses the recorded command" pending.command_id
               (text (field "commandId" (field "nativeInputWindows" sent.args)));
             check string "native producer uses the recorded generation" pending.generation
               (text (field "generation" (field "nativeInputWindows" sent.args)))
           | Ready _->fail "native raw call preceded the recorded intent")
         | None->fail "the peer is not bound");
        let capture=raw_capture sent (if mode="cleanup-malformed" then "cleanup" else mode) in
        answered (obj (["capture",capture] @ if mode="cleanup-malformed" then ["nativeError",
          obj ["code",str "EGO_PAGE_DIALOG_OPENED";"private",str "PRIVATE_NATIVE_HEADER_SENTINEL"]] else []))
      | "page.target_input"->incr next_calls;answered (obj ["urlBefore",str observed_url;"receipt",obj [];
          "error",`Null;"tab",obj ["url",str observed_url;"title",str "Slack"]])
      | step->failf "raw typing unexpectedly ran %s" step) in
    bound:=Some peer;
    ignore (dispatch peer Live.Tabs_list (obj []));
    let prior=Peer.input_status peer in
    let result=Peer.dispatch ~command_id:("ordinary-raw-" ^ mode) peer ~verb:Live.Page_interact
      (interact_args (Lane.Type_text {document_id="d1";text="a"})) in
    check string "completion distinguishes cleanup and unconfirmed windows" served (failure_kind result);
    private_native_data_stays_private result;
    let _,receipt=public_input_result result in
    if List.mem mode ["normal";"cleanup";"cleanup-malformed"] then begin
      check bool "raw success never forges an SDK action receipt" true (field "receipt" receipt=`Null);
      check bool "completion is a separate public native summary" true (field "nativeCompletion" receipt<>`Null)
    end;
    if mode="guard" then begin
      check bool "proven-unentered restores exact prior readiness" true (Peer.input_status peer=prior);
      check bool "instrumentation effects are not mislabeled before-effect" true (field "effectStarted" receipt=`Bool true)
    end;
    check bool "only completed or proven-unentered input settles" settled
      (match Peer.input_status peer with Input.Ready _->true|Uncertain _->false);
    (match Peer.input_status peer with
     | Input.Uncertain pending->check string "original command remains pending" ("ordinary-raw-" ^ mode) pending.command_id
     | Ready _->());
    check string "the answer reports where input stands" (if settled then "command_settled" else "release_uncertain")
      (reported_readiness peer result);
    let next=dispatch peer Live.Page_interact (interact_args (Lane.Click_target (Lane.Target_ref 12))) in
    check int "the next input runs once, without replaying the raw input" 1 !next_calls;
    check string "the next input is served whatever the earlier readiness" "served" (failure_kind next);
    check int "one Peer raw invocation" 1 !raw_calls)
    ["normal","served",true;"cleanup","partial",true;"cleanup-malformed","partial",true;"guard","unknown",true;
     "dialog","unknown",false;"context","unknown",false;"value","unknown",false]

let test_raw_type_lost_and_private_failures_remain_pending () =
  let module Input=Masc.Browser_ego_input in
  List.iter (fun mode->
    let calls=ref 0 in
    let peer=opened (fun sent->match sent.step with
      | "tabs.list"->answered tabs
      | "page.native_type"->
        incr calls;
        if mode="lost" then Error (Peer.Unobserved "PRIVATE_NATIVE_HEADER_SENTINEL")
        else answered (obj ["capture",`Null;"private",str "PRIVATE_NATIVE_HEADER_SENTINEL"])
      | step->failf "unconfirmed raw input unexpectedly ran %s" step) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let result=Peer.dispatch ~command_id:("uncertain-" ^ mode) peer ~verb:Live.Page_interact
      (interact_args (Lane.Type_text {document_id="d1";text="a"})) in
    check string "a missing reply or capture never settles" "unknown" (failure_kind result);
    private_native_data_stays_private result;
    check bool "original input remains Pending" true
      (match Peer.input_status peer with Input.Uncertain _->true|Ready _->false);
    check int "no raw replay" 1 !calls) ["lost";"malformed"]

let test_raw_type_retains_only_strict_native_diagnostics () =
  let module Input=Masc.Browser_ego_input in
  let diagnostic_fields=["code",str "EGO_PAGE_DIALOG_OPENED";"method",str "Runtime.evaluate";
    "sessionId",str "actual-native-session";"dialog",obj ["type",str "alert";"message",str "owned dialog"]] in
  let diagnostic=obj diagnostic_fields in
  List.iter (fun (valid,native_error)->
    let calls=ref 0 in
    let peer=opened (fun sent->match sent.step with
      | "tabs.list"->answered tabs
      | "page.native_type"->incr calls;answered (obj ["capture",raw_capture sent "guard";"nativeError",native_error])
      | step->failf "native diagnostic unexpectedly dispatched %s" step) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let prior=Peer.input_status peer in
    let result=Peer.dispatch ~command_id:"raw-native-diagnostic" peer ~verb:Live.Page_interact
      (interact_args (Lane.Type_text {document_id="d1";text="a"})) in
    check string "SDK error never becomes a successful input" "unknown" (failure_kind result);
    private_native_data_stays_private result;
    let _,receipt=public_input_result result in
    if valid then begin
      check bool "recognized SDK observation is retained without arbitrary prose" true (field "nativeError" receipt=diagnostic);
      check bool "verified no holding entry restores prior readiness" true (Peer.input_status peer=prior)
    end else begin
      check bool "malformed native diagnostic is not published" true (receipt=`Null);
      check bool "malformed returned evidence keeps intent unresolved" true
        (match Peer.input_status peer with Input.Uncertain _->true|Ready _->false)
    end;
    check int "diagnostic handling does not repeat input" 1 !calls)
    [true,diagnostic;false,obj ["code",str "EGO_PAGE_DIALOG_OPENED";"sessionId",str "actual-native-session"];
     false,obj (("private",str "PRIVATE_NATIVE_HEADER_SENTINEL")::diagnostic_fields)]

let test_workflow_raw_context_is_bound_to_its_actual_pending () =
  let module Input=Masc.Browser_ego_input in
  List.iter (fun mode->
    let calls=ref 0 in
    let peer=opened (fun sent->match sent.step with
      | "tabs.list"->answered tabs
      | "page.native_workflow"->
        incr calls;
        let source=field "expectedSourcePage" sent.args in
        check bool "raw workflow binds source even without popup" true (source<>`Null);
        check string "workflow producer uses the actual command" ("workflow-raw-" ^ mode)
          (text (field "commandId" (field "nativeInputWindows" sent.args)));
        let capture=raw_capture sent (if mode="dialog" then "dialog" else "normal") in
        let pages=obj ["source",source;"current",source;"transitions",`List []] in
        if mode="lost" then Error (Peer.Unobserved "PRIVATE_NATIVE_HEADER_SENTINEL")
        else if mode="malformed" then answered (obj ["private",str "PRIVATE_NATIVE_HEADER_SENTINEL"])
        else if mode="normal" then answered (obj ["completed",`List [obj ["index",`Int 0;
          "method",str "keyboard.type";"receipt",`Null;"nativeInputWindow",capture];
          obj ["index",`Int 1;"method",str "fill";"receipt",obj []]];
          "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool true;
          "failure",`Null;"urlBefore",str observed_url;"url",str observed_url;"title",str "Slack";
          "snapshot",str "same Page snapshot";"chars",`Int (String.length "same Page snapshot");
          "truncated",`Bool false;"pages",pages])
        else answered (obj ["completed",`List [];"effectStarted",`Bool true;"completedEffect",`Bool false;
          "inputReleased",`Bool false;"pages",pages;"failure",obj ["index",`Int 0;
            "method",str "nativeTyping";"message",str "fixed unconfirmed input";"nativeInputWindow",capture]])
      | step->failf "raw workflow unexpectedly dispatched %s" step) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let result=Peer.dispatch ~command_id:("workflow-raw-" ^ mode) peer ~verb:Live.Page_native_workflow
      (obj ["tabId",`Int 1;"expectedUrl",str observed_url;"maxChars",`Int 100;
        "steps",`List [obj ["method",str "keyboard.type";"text",str "a"];
          obj ["method",str "fill";"selector",str "#entry";"text",str "follow-up"]]]) in
    check string "raw workflow completion is independently judged" (if mode="normal" then "served" else "unknown")
      (failure_kind result);
    private_native_data_stays_private result;
    if mode="normal" then begin
      let _,receipt=public_input_result result in
      match field "completed" receipt with
      | `List (raw::_)->
        check bool "raw workflow receipt remains null" true (field "receipt" raw=`Null);
        check bool "workflow public summary survives Peer projection" true (field "nativeCompletion" raw<>`Null)
      | `Null|`Bool _|`Int _|`Intlit _|`Float _|`String _|`Assoc _|`List [] -> fail "completed raw workflow progress absent"
    end;
    check bool "only exact completed workflow window settles intent" (mode="normal")
      (match Peer.input_status peer with Input.Ready _->true|Uncertain _->false);
    check int "one workflow invocation, never replayed" 1 !calls) ["normal";"dialog";"lost";"malformed"]

(* Native clicks, double-clicks and drags can open a dialog before release.
   Only their declared receipt without [dialog] settles the input; the next
   input runs either way. *)
let test_a_target_gesture_settles_only_from_the_receipt_it_returns () =
  let drag = Lane.Drag_to {source="#source";destination="#destination"} in
  List.iter (fun gesture ->
  let tab = obj ["url",str observed_url;"title",str "Slack"] in
  let drag_reply fields = answered (obj (["urlBefore",str observed_url;"tab",tab] @ fields)) in
  let failed_after_start = Ok (Peer.result_marker ^ Yojson.Safe.to_string (obj ["ok",`Bool false;"error",str "native failed"]) ^ "\n") in
  List.iter (fun (name, reply, first, settles) ->
    let asked = ref [] in
    let peer = opened (fun sent ->
      asked := sent.step :: !asked;
      match sent.step with
      | "tabs.list" -> answered tabs
      | "page.target_input" -> reply
      | other -> failf "%s unexpectedly dispatched %s" name other) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    check string (name ^ " answers the gesture") first
      (failure_kind (dispatch peer Live.Page_interact (interact_args gesture)));
    check bool (name ^ " settles only from a declared receipt") settles
      (match Peer.input_status peer with
       | Masc.Browser_ego_input.Ready Masc.Browser_ego_input.Command_settled -> true
       | Masc.Browser_ego_input.Ready (Masc.Browser_ego_input.Release_uncertain _)
       | Masc.Browser_ego_input.Uncertain _ -> false);
    let before = List.length !asked in
    ignore (dispatch peer Live.Page_interact (interact_args gesture));
    check int (name ^ " lets the next input run") (before + 1) (List.length !asked))
    [ "a receipt object", drag_reply ["receipt",obj [];"error",`Null], "served", true;
      "a receipt that names a dialog", drag_reply ["receipt",obj ["dialog",ego_dialog "confirm" "sure?"];"error",`Null], "served", false;
      "a void receipt", drag_reply ["receipt",`Null;"error",`Null], "unknown", false;
      "a missing receipt", drag_reply ["error",`Null], "unknown", false;
      "a receipt that is not an object", drag_reply ["receipt",str "done";"error",`Null], "unknown", false;
      "a caught failure", drag_reply ["receipt",obj [];"error",str "native drag interrupted"], "unknown", false;
      "a lost answer", Error (Peer.Unobserved "lost"), "unknown", false;
      "a timed out answer", Error Peer.Timed_out, "unknown", false;
      "a script failure after the start", failed_after_start, "unknown", false;
      "an unreadable answer", Ok "no answer line", "unknown", false;
      (* One reply read by one rule: whatever the call cannot read whole settles nothing. *)
      "a receipt with a member the SDK does not declare", drag_reply ["receipt",obj ["error",str "boom";"ok",`Bool false];"error",`Null], "unknown", false;
      "a null dialog", drag_reply ["receipt",obj ["dialog",`Null];"error",`Null], "unknown", false;
      "a popup without its targetId", drag_reply ["receipt",obj ["popups",`List [obj ["label",str "p2"]]];"error",`Null], "unknown", false;
      "a popup without its label", drag_reply ["receipt",obj ["popups",`List [obj ["label",str "";"targetId",str "T2"]]];"error",`Null], "unknown", false;
      "a popup with an empty targetId", drag_reply ["receipt",obj ["popups",`List [obj ["label",str "p2";"targetId",str ""]]];"error",`Null], "unknown", false;
      "a popup with a member the SDK does not declare", drag_reply ["receipt",obj ["popups",`List [obj ["label",str "p2";"targetId",str "T2";"url",str observed_url]]];"error",`Null], "unknown", false;
      "a receipt with one declared popup", drag_reply ["receipt",obj ["popups",`List [obj ["label",str "p2";"targetId",str "T2"]]];"error",`Null], "served", true;
      "a reply without its starting URL", answered (obj ["receipt",obj [];"error",`Null;"tab",tab]), "unknown", false;
      "a reply without its tab", answered (obj ["urlBefore",str observed_url;"receipt",obj [];"error",`Null]), "unknown", false;
      "a refusal before the drag", refused "observed_url_changed", "before effect", true;
      "a script that never started", Error (Peer.Unstarted "no node here"), "before effect", true ])
    [drag; Lane.Click "#source"; Lane.Double_click (Lane.Selector "#source");
     Lane.Click_target (Lane.Target_ref 12); Lane.Double_click_target (Lane.Target_ref 12)]

let test_target_dialog_keeps_release_uncertain_until_a_clean_receipt () =
  let module Input=Masc.Browser_ego_input in
  let dialog=ego_dialog "alert" "mousedown interrupted" in
  let input_reply receipt = answered (obj ["urlBefore",str observed_url;
    "tab",obj ["url",str observed_url;"title",str "Slack"];"receipt",receipt;"error",`Null]) in
  List.iter (fun gesture ->
    let asked=ref [] and reply=ref (input_reply (obj ["dialog",dialog])) in
    let peer=opened (fun sent ->
      asked:=sent.step :: !asked;
      match sent.step with
      | "tabs.list" -> answered tabs
      | "page.target_input" -> !reply
      | "page.dialog" -> answered (obj ["answered",`Bool true;"dialog",dialog])
      | other -> failf "unexpected target recovery step %s" other) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let first=Peer.dispatch ~command_id:"original-target-gesture" peer ~verb:Live.Page_interact (interact_args gesture) in
    check string "the original dialog remains a served observation" "served" (failure_kind first);
    check string "the dialog answer reports release as uncertain" "release_uncertain" (reported_readiness peer first);
    let pending=match Peer.input_status peer with
      | Input.Uncertain pending -> pending
      | Ready _ -> fail "dialog-interrupted gesture lost its original input" in
    check bool "pending input belongs to the original command and Page" true
      (pending.command_id="original-target-gesture" && pending.page_label="p1");
    check string "answering the dialog succeeds" "served" (failure_kind (dispatch peer Live.Page_act
      (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Accept_dialog None}))));
    check bool "answering the dialog preserves the exact pending generation" true
      (Peer.input_status peer=Input.Uncertain pending);
    List.iter (fun refused_reply ->
      reply:=refused_reply;
      let before=List.length !asked in
      check string "input that never starts is refused before an effect" "before effect"
        (failure_kind (dispatch peer Live.Page_interact (interact_args gesture)));
      check int "the input runs while release is uncertain" (before + 1) (List.length !asked);
      check bool "pre-effect refusal restores the earlier uncertain release" true
        (Peer.input_status peer=Input.Ready (Input.Release_uncertain pending)))
      [refused "observed URL changed"; Error (Peer.Unstarted "no node here")];
    reply:=input_reply (obj []);
    let settled=dispatch peer Live.Page_interact (interact_args gesture) in
    check string "a new original gesture completes" "served" (failure_kind settled);
    check string "its answer reports command settlement" "command_settled" (reported_readiness peer settled);
    check bool "the SDK clean receipt establishes command settlement" true
      (Peer.input_status peer=Input.Ready Input.Command_settled))
    [Lane.Click "#source"; Lane.Double_click_target (Lane.Target_ref 12)]

(* 2026-11-03: a click on text="dev-frontend" matched 8 elements; the SDK threw
   ElementResolutionError before any press. *)
let test_a_gesture_refused_before_its_press_keeps_input () =
  let module Input=Masc.Browser_ego_input in
  let refusal name kind = answered (obj ["urlBefore",str observed_url;"receipt",`Null;
    "error",str "Locator text=\"dev-frontend\" matched 8 elements";"thrown",obj ["name",name;"kind",kind]]) in
  let reply=ref (refusal (str "ElementResolutionError") (str "permanent")) and asked=ref [] in
  let peer=opened (fun sent ->
    asked:=sent.step :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.target_input" -> !reply
    | other -> failf "unexpected refused-gesture step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let drag = Lane.Drag_to {source="#source";destination="#destination"} in
  List.iter (fun (name, kind, action) ->
    reply := refusal (str "ElementResolutionError") (str kind);
    (match dispatch peer Live.Page_interact (interact_args action) with
     | Error (Live.Observed_failure {disposition=Live.Uncertain;receipt;_}) ->
       check string (name ^ ": the SDK kind is reported") kind (text (field "kind" (field "refusedBeforePress" receipt)));
       check string (name ^ ": the answer says the input is free") "command_settled" (text (field "inputReadiness" receipt))
     | Ok _ | Error _ -> fail (name ^ ": a refused gesture must be an observed failure with an uncertain effect"));
    check bool (name ^ ": nothing is pending") true (Peer.input_status peer=Input.Ready Input.Command_settled))
    ["click","permanent",Lane.Click "#channel";
     "double click","transient",Lane.Double_click (Lane.Selector "#channel");
     "drag","permanent",drag];
  reply := refusal (str "TimeoutError") (str "transient");
  check string "another SDK error stays unknown" "unknown"
    (failure_kind (dispatch peer Live.Page_interact (interact_args (Lane.Click "#channel"))));
  let pending_after label =
    match Peer.input_status peer with
    | Input.Ready _ -> fail (label ^ ": no input was pending")
    | Input.Uncertain pending -> pending in
  let earlier=pending_after "after the unknown error" in
  reply := refusal (str "ElementResolutionError") (str "permanent");
  (match dispatch peer Live.Page_interact (interact_args (Lane.Click "#channel")) with
   | Error (Live.Observed_failure {disposition=Live.Uncertain;receipt;_}) ->
     check string "a refusal while release is uncertain still reports it" "release_uncertain"
       (text (field "inputReadiness" receipt))
   | Ok _ | Error _ -> fail "a refused gesture after an unknown error must be an observed failure with an uncertain effect");
  check bool "a refusal keeps the earlier uncertain release and its generation" true
    (match Peer.input_status peer with
     | Input.Ready (Input.Release_uncertain kept) -> kept.generation=earlier.generation
     | Input.Ready Input.Command_settled | Input.Uncertain _ -> false);
  List.iter (fun (label, frame) ->
    reply := answered (obj frame);
    check string (label ^ " stays unknown") "unknown"
      (failure_kind (dispatch peer Live.Page_interact (interact_args (Lane.Click "#channel"))));
    ignore (pending_after label))
    ["a frame without the thrown error",
       ["urlBefore",str observed_url;"receipt",`Null;"error",str "native click failed"];
     "a refusal beside a receipt",
       ["urlBefore",str observed_url;"receipt",obj [];"error",str "native click failed";
        "thrown",obj ["name",str "ElementResolutionError";"kind",str "permanent"]]]

(* The commands that press without a selector: a point, a key, a touch, and the
   click that opens a file chooser. Each counts as held while it runs. What the
   SDK says of its release settles it, a lost or empty answer leaves it uncertain
   until the next release that is shown, and a command that presses nothing
   leaves the word as it was. *)
let test_every_press_says_how_it_ended () =
  let module Input=Masc.Browser_ego_input in
  let path = Filename.concat (Unix.realpath (capture_directory ())) "note.txt" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel "hello");
  let point = {Lane.Pointer.x=0.5;y=0.25} in
  let enter = match Lane.Keyboard.of_wire ~key:"Enter" ~modifiers:[] with
    | Ok key -> key | Error message -> fail message in
  let interact action = Live.Page_interact, interact_args action in
  List.iter (fun (name, press) ->
    let reply = ref (fun (_ : sent) -> fail "no reply set") and bound = ref None and while_it_ran = ref None in
    let peer = opened (fun sent -> match sent.step with
      | "tabs.list" -> answered tabs
      | "page.target" -> answered resolved
      | "page.pointer" | "page.keyboard" | "page.touch" | "page.choose_files" ->
        while_it_ran := Option.map Peer.input_status !bound;
        !reply sent
      | other -> failf "%s unexpectedly dispatched %s" name other) in
    bound := Some peer;
    ignore (dispatch peer Live.Tabs_list (obj []));
    let says sdk (sent : sent) = match sent.step with
      | "page.choose_files" ->
        answered (obj ["error",`Null;"sdkAnswer",sdk;"thrown",`Null;"dialog",`Null;"tab",`Null])
      | _ -> input_answer ~sdk () in
    let moved _ = refused "the page moved" in
    let ends label (verb, args) answer outcome word =
      reply := answer;
      let result = Peer.dispatch ~command_id:label peer ~verb args in
      check string (name ^ ", " ^ label) outcome (failure_kind result);
      check string (name ^ ", " ^ label ^ ", its word") word (reported_readiness peer result) in
    ends "answered" press (says (obj [])) "served" "command_settled";
    check bool (name ^ " is held while it runs") true
      (match !while_it_ran with
       | Some (Input.Uncertain pending) -> pending.command_id="answered" && pending.page_label="p1"
       | Some (Input.Ready _) | None -> false);
    ends "refused before its press" press moved "before effect" "command_settled";
    ends "lost" press (fun _ -> Error Peer.Timed_out) "unknown" "release_uncertain";
    ends "refused after a lost one" press moved "before effect" "release_uncertain";
    ends "followed by a hover" (interact (Lane.Hover_at {point;viewport})) (says (obj [])) "served" "release_uncertain";
    ends "answered again" press (says (obj [])) "served" "command_settled";
    ends "cut by a dialog" press (says (obj ["dialog",ego_dialog "alert" "stop"])) "served" "release_uncertain";
    ends "answered with nothing" press (says `Null) "served" "release_uncertain")
    [ "click_at", interact (Lane.Click_at {point;viewport;button=Lane.Pointer.Secondary});
      "double_click_at", interact (Lane.Double_click_at {point;viewport});
      "a click on a scene node", interact (Lane.Click_node {document_id="d1";node_id="send"});
      "press_key", interact (Lane.Press_key {document_id="d1";key=enter});
      "tap_at", interact (Lane.Tap_at {point;viewport});
      "swipe", interact (Lane.Swipe {from=point;to_={x=0.75;y=0.25};viewport;via=[];duration_ms=0});
      "the click that opens a chooser", (Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;
        interaction=Lane.Action.Upload {target=Lane.Action.Chooser_opener "#attach";paths=[path]}})) ]

(* Taps and swipes are CDP touch events on an ego Page. A tap sends one
   point; a swipe fills each BiDi segment with a point every 16 ms, each with
   the wait before it. Both run the BiDi pointer guard, mark snapshot refs
   stale, and a swipe longer than the command's window never runs. *)
let test_touch_is_cdp_touch_on_the_page () =
  let asked = ref [] in
  let reply = ref (input_answer ()) in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.touch" -> !reply
    | other -> failf "unexpected touch step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let runs () = List.length !asked in
  let gesture action = dispatch peer Live.Page_interact (interact_args action) in
  let points json = List.map (fun point -> List.map to_int (Yojson.Safe.Util.to_list point)) (Yojson.Safe.Util.to_list json) in
  (match gesture (Lane.Tap_at {point={x=0.5;y=0.25};viewport}) with
   | Ok receipt ->
     check string "the action" "tap_at" (text (field "action" receipt));
     check string "the page it was sent to" observed_url (text (field "urlBefore" receipt));
     check bool "snapshot refs are stale" true (field "refsInvalidated" receipt = `Bool true)
   | other -> failf "the tap was %s" (failure_kind other));
  let sent = List.hd !asked in
  check (list int) "a tap presses at its pixel" [400; 150] (List.map to_int (Yojson.Safe.Util.to_list (field "start" sent.args)));
  check (list (list int)) "and moves nowhere" [] (points (field "moves" sent.args));
  check bool "the guard is the pointer guard the BiDi connection runs" true
    (String_util.contains_substring (text (field "guard" sent.args)) Masc.Browser_interaction.pointer_guard_script);
  let swipe ~duration_ms ~via = Lane.Swipe {from={x=0.25;y=0.5};to_={x=0.75;y=0.5};viewport;via;duration_ms} in
  (match gesture (swipe ~duration_ms:32 ~via:[]) with
   | Ok _ -> ()
   | other -> failf "the swipe was %s" (failure_kind other));
  check (list (list int)) "a straight swipe passes its midpoint, a point every 16 ms"
    [[300;300;16]; [400;300;16]; [500;300;16]; [600;300;16]] (points (field "moves" (List.hd !asked).args));
  (match gesture (swipe ~duration_ms:0 ~via:[{Lane.Pointer.x=0.5;y=0.25}]) with
   | Ok _ -> ()
   | other -> failf "the quick swipe was %s" (failure_kind other));
  check (list (list int)) "a 0 ms segment is one point at once" [[400;150;0]; [600;300;0]]
    (points (field "moves" (List.hd !asked).args));
  let before = runs () in
  check bool "a swipe longer than the window is refused before it starts" true
    (contains (before_effect "a long swipe" (gesture (swipe ~duration_ms:100_000_000 ~via:[]))) "shorter durationMs");
  check int "and runs nothing" before (runs ());
  reply := refused "observed_viewport_changed";
  check string "a page whose viewport moved is refused before the touch" "observed_viewport_changed"
    (before_effect "a moved page" (gesture (Lane.Tap_at {point={x=0.5;y=0.25};viewport})));
  reply := input_answer ~error:(str "the touch was cancelled after Target closed") ();
  check string "a touch that failed after its press is unknown" "unknown"
    (failure_kind (gesture (Lane.Tap_at {point={x=0.5;y=0.25};viewport})))

(* What leaves the peer says where input stands and which SDK process ran
   it, failures included. *)
let test_every_answer_carries_the_input_state () =
  let module Input=Masc.Browser_ego_input in
  let dialog=ego_dialog "alert" "mousedown interrupted" in
  let input_reply receipt = answered (obj ["urlBefore",str observed_url;
    "tab",obj ["url",str observed_url;"title",str "Slack"];"receipt",receipt;"error",`Null]) in
  let reply=ref (input_reply (obj ["dialog",dialog])) in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.target_input" -> !reply
    | other -> failf "unexpected input-state step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let gesture=interact_args (Lane.Click "#source") in
  ignore (dispatch peer Live.Page_interact gesture);
  check bool "the interrupted gesture left pending input" true
    (match Peer.input_status peer with Input.Uncertain _ -> true | Input.Ready _ -> false);
  let receipt_of label = function
    | Error (Live.Observed_failure {receipt;_} | Live.Partial_failure {receipt;_}) -> receipt
    | Ok _ | Error (Live.Before_effect _ | Live.Outcome_unknown _) -> fail (label ^ ": no failure receipt") in
  let stamped result = Peer.with_session_state peer ~sdk_process_started_at:(Some 12.5) result in
  let held label receipt =
    check string (label ^ ": readiness") "release_uncertain" (text (field "inputReadiness" receipt));
    check bool (label ^ ": SDK process") true (field "sdkProcessStartedAt" receipt = `Float 12.5) in
  (match stamped (dispatch peer Live.Page_interact gesture) with
   | Ok value -> held "the next input" value
   | Error _ as other -> failf "the next input while release is uncertain was %s" (failure_kind other));
  let refusal=stamped (Error (Live.Before_effect "refused")) in
  check string "a refusal stays before any effect" "before effect" (failure_kind refusal);
  held "a refusal" (receipt_of "a refusal" refusal);
  let unknown=stamped (Error (Live.Outcome_unknown "lost answer")) in
  check string "an unknown outcome stays unknown" "unknown" (failure_kind unknown);
  held "an unknown outcome" (receipt_of "an unknown outcome" unknown);
  (match stamped (dispatch peer Live.Browser_info (obj [])) with
   | Ok value -> held "a read while held" value
   | Error _ -> fail "a read while input is held was not served");
  let partial=receipt_of "a partial failure"
    (stamped (Error (Live.Partial_failure {tab_id=1;message="partial";receipt=obj ["step",`Int 1]}))) in
  held "a partial failure" partial;
  check int "a partial receipt keeps its own fields" 1 (Yojson.Safe.Util.to_int (field "step" partial));
  reply:=input_reply (obj []);
  ignore (dispatch peer Live.Page_interact gesture);
  let after=receipt_of "a failure after a clean receipt"
    (Peer.with_session_state peer ~sdk_process_started_at:None (Error (Live.Before_effect "refused"))) in
  check string "after a clean receipt the readiness is settled" "command_settled" (text (field "inputReadiness" after));
  check bool "no running SDK process answers null" true
    (List.assoc_opt "sdkProcessStartedAt" (Yojson.Safe.Util.to_assoc after) = Some `Null)

let test_chooser_upload_runs_after_uncertain_pointer_release () =
  let directory = Unix.realpath (capture_directory ()) in
  let path = Filename.concat directory "owned-upload.txt" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel "fixture");
  let native_drag = Lane.Drag_to {source="#source";destination="#destination"} in
  List.iter (fun (name, drag) ->
    let asked = ref [] in
    let peer = opened (fun sent ->
      asked := sent.step :: !asked;
      match sent.step with
      | "tabs.list" -> answered tabs
      | "page.target_input" -> answered (obj ["error",str "input release unconfirmed"])
      | "page.upload" -> answered (obj ["error",`Null;"dialog",`Null;"tab",`Null])
      | "page.choose_files" -> answered (obj ["error",`Null;"sdkAnswer",obj [];"thrown",`Null;"dialog",`Null;"tab",`Null])
      | other -> failf "%s unexpectedly dispatched %s" name other) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    check string (name ^ " leaves release uncertain") "unknown"
      (failure_kind (dispatch peer Live.Page_interact (interact_args drag)));
    let upload target = dispatch peer Live.Page_act
      (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target;paths=[path]}})) in
    (match upload (Lane.Action.Chooser_opener "#attach") with
     | Ok receipt -> check string (name ^ " chooser upload answers for its own click") "command_settled"
         (text (field "inputReadiness" receipt))
     | Error _ as other -> failf "%s chooser upload after uncertain release was %s" name (failure_kind other));
    check string (name ^ " delegates chooser upload to the SDK") "page.choose_files" (List.hd !asked);
    check string (name ^ " permits upload without pointer input") "served"
      (failure_kind (upload (Lane.Action.File_input "#file")));
    check string (name ^ " delegates file-input upload to SDK") "page.upload" (List.hd !asked)
  ) ["native drag", native_drag]

(* The target script runs in node against a stand-in for ego's agent page at
   [url]. [act] is what its native Page method answers; with an open dialog the page answers no URL read, as ego's
   does. The stand-in prints the calls the script made and the cursor label
   each click carried; ego's fill takes no options. *)
let target_stand_in ~url ~blocked ~act = Printf.sprintf {js|
const seen = [];
const labels = [];
let currentUrl = %s;
let dialogOpen = %b;
process.on("exit", () => { console.log("seen " + JSON.stringify(seen)); console.log("labels " + JSON.stringify(labels)); });
const page = {
  info: async () => { seen.push("info"); return dialogOpen ? {url: currentUrl, dialog: {type: "alert", message: "Hold on", defaultPrompt: ""}} : {url: currentUrl}; },
  url: async () => { seen.push("url"); if (dialogOpen) throw new Error("PageDialogOpenedError: Runtime.evaluate cannot run while a JavaScript alert dialog is open"); return currentUrl; },
  click: async (target, options) => { seen.push("click " + target); labels.push(options === undefined ? null : options.label); %s },
  fill: async (target, text, options) => { seen.push("fill " + target + " " + text + (options === undefined ? "" : " with options")); %s },
  hover: async target => { seen.push("hover " + target); %s },
  dblclick: async target => { seen.push("double_click " + target); %s },
};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", targetId: "T1", openedBy: "agent", url: currentUrl, title: "Slack"}],
  page: () => page,
});
|js} (Yojson.Safe.to_string (`String url)) blocked act act act act

let test_a_snapshot_target_is_found_by_ego_and_checked_first () =
  let url = ref observed_url and blocked = ref false and act = ref "return {};" in
  let asked = ref [] and output = ref "" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "page.target_input" ->
      asked := sent :: !asked;
      output := in_node (target_stand_in ~url:!url ~blocked:!blocked ~act:!act ^ script);
      Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let printed prefix = match List.find_opt (String.starts_with ~prefix) (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.to_string (Yojson.Safe.from_string (after ~prefix line))
    | None -> fail "the stand-in did not say what it saw" in
  let seen () = printed "seen " in
  let on ?actor action = dispatch ?actor peer Live.Page_interact (interact_args action) in
  let answer label = function
    | Ok answer -> Yojson.Safe.to_string answer
    | other -> failf "%s was %s" label (failure_kind other) in
  let click target = on (Lane.Click_target target) in
  let release_stays_uncertain () =
    check bool "an interrupted target gesture leaves release uncertain" true
      (match Peer.input_status peer with Masc.Browser_ego_input.Uncertain _ -> true | Ready _ -> false) in
  check string "a ref is clicked by ego once it names one element"
    (Yojson.Safe.to_string (obj ["inputReadiness",str "command_settled";"tabId",`Int 1;"action",str "click";"target",obj ["ref",`Int 12];
      "urlBefore",str observed_url;"url",str observed_url;"title",str "Slack"]))
    (answer "ref click" (click (Lane.Target_ref 12)));
  check string "the dialog and URL checks come before native input" {|["info","url","click @12"]|} (seen ());
  check string "ego's click carries the cursor label" {|["MASC · agent · click"]|} (printed "labels ");
  ignore (answer "named click" (on ~actor:"keeper/fixture-peer" (Lane.Click_target (Lane.Target_ref 12))));
  check string "and names the actor" {|["MASC · keeper/fixture-peer · click"]|} (printed "labels ");
  ignore (answer "role" (click (Lane.Target_role {role="button";name="Say \"hi\"";exact=true})));
  check string "a role target is ego's role locator with a JSON name"
    {|["info","url","click loc=role:button[name=\"Say \\\"hi\\\"\"]"]|} (seen ());
  ignore (answer "part of a name" (click (Lane.Target_role {role="link";name="Docs";exact=false})));
  check bool "a part of a name is name*=" true (contains (seen ()) {|loc=role:link[name*=\"Docs\"]|});
  ignore (answer "text" (click (Lane.Target_text {text="Send";exact=false})));
  check bool "part of a text is unquoted" true (contains (seen ()) "click text=Send");
  ignore (answer "exact text" (click (Lane.Target_text {text="Send now";exact=true})));
  check bool "an exact text is ego's quoted text" true (contains (seen ()) {|click text=\"Send now\"|});
  ignore (answer "fill" (on (Lane.Fill_target {target=Lane.Target_ref 5;text="Ada"})));
  check string "a fill gives ego its text and no label, which ego's fill refuses" {|["info","url","fill @5 Ada"]|} (seen ());
  ignore (answer "hover" (on (Lane.Hover_target (Lane.Target_ref 12))));
  check string "hover uses ego's element resolver and native input"
    {|["info","url","hover @12"]|} (seen ());
  ignore (answer "double-click" (on (Lane.Double_click_target (Lane.Target_ref 12))));
  check string "double-click uses ego's element resolver and native input"
    {|["info","url","double_click @12"]|} (seen ());
  act := {|return {popups: [{label: "p7", targetId: "T7"}]};|};
  check bool "an opened page is answered with its tab number" true
    (contains (answer "popup" (click (Lane.Target_ref 4))) {|"popups":[{"tabId":7,"label":"p7"}]|});
  act := {|dialogOpen = true; return {dialog: {url: "u", frameId: "F", type: "prompt", message: "Name?", hasBrowserHandler: true, defaultPrompt: "Ada"}};|};
  let with_dialog = answer "dialog" (click (Lane.Target_ref 3)) in
  check bool "a raised dialog is answered in the surface's shape" true
    (contains with_dialog {|"dialog":{"type":"prompt","message":"Name?","defaultValue":"Ada"}|});
  check bool "and the tab's row still says where the page is" true
    (contains with_dialog (Printf.sprintf {|"url":%S|} observed_url));
  check string "the page itself is not read after the dialog" {|["info","url","click @3"]|} (seen ());
  release_stays_uncertain ();
  act := "return {};";
  let runs = List.length !asked in
  let refused label result = match result with
    | Error (Live.Before_effect detail) -> detail
    | other -> failf "%s was %s" label (failure_kind other) in
  blocked := true;
  check bool "a page blocked on a dialog is refused before any effect" true
    (contains (refused "blocked page" (click (Lane.Target_ref 12))) "blocked on a JavaScript dialog");
  check string "and ego is asked only whether a dialog is open" {|["info"]|} (seen ());
  blocked := false;
  url := "https://app.slack.com/other";
  check bool "a page at another URL is refused before any effect" true
    (contains (refused "moved page" (click (Lane.Target_ref 12))) "not at expectedUrl");
  check bool "and ego is not asked to find the target" false (contains (seen ()) "wait");
  url := observed_url;
  act := {|throw new Error('Locator text="A" matched 2 elements');|};
  (match click (Lane.Target_text {text="A";exact=true}) with
   | Error (Live.Outcome_unknown detail | Live.Observed_failure {disposition=Live.Uncertain;message=detail;_}) -> check bool "native ambiguity is uncertain" true (contains detail "matched 2 elements")
   | other -> failf "native ambiguity was %s" (failure_kind other));
  release_stays_uncertain ();
  act := {|throw new Error("Target closed");|};
  (match click (Lane.Target_ref 12) with
   | Error (Live.Outcome_unknown detail | Live.Observed_failure {disposition=Live.Uncertain;message=detail;_}) -> check bool "a failed click is unknown and asks for a read" true (contains detail "read tab 1")
   | other -> failf "a failed click was %s" (failure_kind other));
  check int "each of them was one run" (runs + 4) (List.length !asked);
  let mail = tab_number peer "T9" in
  let before = List.length !asked in
  check bool "an operator tab is refused without a run" true
    (match dispatch peer Live.Page_interact (interact_args ~tab_id:mail (Lane.Click_target (Lane.Target_ref 1))) with
     | Error (Live.Before_effect _) -> true | Ok _ | Error (Live.Partial_failure _ | Live.Outcome_unknown _ | Live.Observed_failure _) -> false);
  check int "no script ran for it" before (List.length !asked)

(* The first CDP call of an emulation may have taken effect when it throws. *)
let test_an_emulation_call_that_threw_is_not_told_as_nothing_done () =
  let peer = peer_in_node ~step:"page.emulation" ~space:(ref {js|
const page = {label: "p1",
  info: async () => ({url: "https://a.test/", title: "A", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
  evaluate: async () => ({origin: "https://a.test", locale: "fr-FR", timeZone: "Asia/Seoul", geolocationPermission: "prompt"}),
  cdp: async () => { throw new Error("Timeout exceeded"); }};
const taskSpace = async () => ({ownership: "agent", page: () => page,
  tabs: async () => [{label: "p1", targetId: "T1", openedBy: "agent", url: "https://a.test/", title: "A", active: true}]});
|js}) in
  match dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=1;
      interaction=Lane.Action.Set_emulation {geolocation=None;locale=Some "fr-FR";timezone=None}})) with
  | Error (Live.Observed_failure {disposition=Live.Uncertain;message;receipt}) ->
    check bool "the failed call and what to read" true
      (contains message "locale: Timeout exceeded" && contains message "read its environment");
    check string "no step is confirmed" "[]" (Yojson.Safe.to_string (field "applied" receipt))
  | other -> failf "an emulation call that threw was %s" (failure_kind other)

(* Inventory stays usable when an explicit dialog read fails. Answers use
   native boolean evidence, never a prerequisite metadata read. *)
let test_dialog_inventory_and_answers_do_not_require_info () =
  let asked = ref [] and reply = ref (fun (_ : sent) -> fail "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with "tabs.list" -> answered tabs | _ -> !reply sent) in
  let listed ()=match dispatch peer Live.Tabs_list (obj []) with
    | Ok (`List rows) -> rows | Ok _|Error _ -> fail "bare inventory failed" in
  let rows=listed () in
  check int "all native tabs remain usable" 3 (List.length rows);
  check bool "inventory makes no clean-dialog claim" true
    (List.for_all (fun row -> field "dialogObservation" row=str "unobserved" && field "dialog" row=`Null) rows);
  let selected=Result.get_ok (Masc.Browser_surface.inventory_tab ~tab_id:1 (`List rows)) in
  check string "unknown dialog coverage does not invalidate selection" "https://app.slack.com/" selected.url;
  let runs ()=List.length !asked and last ()=List.hd !asked in
  let context= obj ["tabId",`Int 1;"mode",str "dialog"] in
  let read ()=dispatch peer Live.Page_context context in
  let prompt=ego_dialog ~default:"def" "prompt" "name?" in
  reply := (fun _ -> answered (obj ["dialog",prompt]));
  (match read () with
   | Ok value -> check bool "explicit read observes the native dialog" true
       (field "dialogObservation" value=str "observed" && field "dialog" value=
        obj ["type",str "prompt";"message",str "name?";"defaultValue",str "def"])
   | Error _ -> fail "explicit dialog read failed");
  check string "existing context verb carries the read" "page.context" (last ()).step;
  reply := (fun _ -> answered (obj ["dialog",`Null]));
  (match read () with
   | Ok value -> check bool "native successful read alone can observe none" true
       (field "dialogObservation" value=str "observed" && field "dialog" value=`Null)
   | Error _ -> fail "native no-dialog read failed");
  reply := (fun _ -> failed "CDP request timed out: Runtime.evaluate");
  check string "native metadata failure stays a read failure" "CDP request timed out: Runtime.evaluate"
    (before_effect "explicit dialog read" (read ()));
  check bool "failed metadata cannot erase inventory" true (listed ()=rows);
  let act ?(tab_id=1) interaction = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id;interaction})) in
  reply := (fun _ -> answered (obj ["answered",`Bool true]));
  (match act (Lane.Action.Accept_dialog (Some "Vincent")) with
   | Ok receipt -> check bool "native true answers without invented metadata" true
       (field "answered" receipt=`Bool true && field "dialogObservation" receipt=str "unobserved" && field "dialog" receipt=`Null)
   | Error _ -> fail "native true answer failed");
  check string "on the observed Page label" "p1" (text (field "label" (last ()).args));
  check bool "same numeric Space bound before answer" true (field "spaceId" (last ()).args=`Int 51);
  check bool "accepts exact prompt text" true
    (field "accept" (last ()).args=`Bool true && field "text" (last ()).args=str "Vincent");
  ignore (act Lane.Action.Dismiss_dialog);
  check bool "dismissal stays a distinct native method" true (field "accept" (last ()).args=`Bool false);
  List.iter (fun malformed ->
    reply := (fun _ -> answered malformed);
    match act Lane.Action.Dismiss_dialog with
    | Error (Live.Outcome_unknown _) -> ()
    | other -> failf "missing native true receipt was %s" (failure_kind other))
    [obj [];obj ["answered",`Null];obj ["answered",`Bool false];obj ["answered",str "true"];obj ["answered",`Int 1]];
  reply := (fun _ -> refused "no dialog is open in this tab");
  check string "native false refuses before effect" "no dialog is open in this tab"
    (before_effect "no dialog" (act Lane.Action.Dismiss_dialog));
  reply := (fun _ -> failed "Target closed");
  (match act Lane.Action.Dismiss_dialog with
   | Error (Live.Outcome_unknown _ | Live.Observed_failure {disposition=Live.Uncertain;_}) -> ()
   | other -> failf "lost native answer was %s" (failure_kind other));
  let mail = tab_number peer "T9" in
  let before=runs () in
  ignore (before_effect "unmanaged Page" (act ~tab_id:mail Lane.Action.Dismiss_dialog));
  check int "unmanaged Page is never answered" before (runs ())

(* An input whose page opened a dialog answers with it; a page already
   blocked is refused before any input. *)
let test_an_input_that_opens_a_dialog_answers_with_it () =
  let reply = ref (fun (_ : sent) -> fail "no reply set") in
  let peer = opened (fun sent -> match sent.step with "tabs.list" -> answered tabs | _ -> !reply sent) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let interact action = dispatch peer Live.Page_interact (interact_args action) in
  let row = obj ["url",str observed_url;"title",str "Slack"] in
  reply := (fun sent -> match sent.step with
    | "page.target" -> answered resolved
    | "page.pointer" -> answered (obj ["guard",page_summary;"dialog",ego_dialog "confirm" "sure?";"tab",row;"error",`Null;
        "sdkAnswer",obj ["dialog",ego_dialog "confirm" "sure?"]])
    | other -> failf "unexpected step %s" other);
  (match interact (Lane.Click_node {document_id="d1";node_id="send"}) with
   | Ok receipt -> check string "the click and the dialog it opened"
       {|{"inputReadiness":"release_uncertain","tabId":1,"action":"click","urlBefore":"https://app.slack.com/","url":"https://app.slack.com/","title":"Slack","dialog":{"type":"confirm","message":"sure?"}}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "a click that opened a dialog was %s" (failure_kind other));
  reply := (fun _ -> answered (obj ["dialog",ego_dialog "alert" "saved";"tab",row]));
  (match interact (Lane.Fill_node {target={document_id="d1";node_id="message"};text="hi"}) with
   | Error (Live.Partial_failure {tab_id; receipt; message}) ->
     check int "the tab" 1 tab_id;
     check string "where it is and the dialog"
       {|{"inputReadiness":"release_uncertain","tabId":1,"action":"fill","url":"https://app.slack.com/","title":"Slack","dialog":{"type":"alert","message":"saved"}}|}
       (Yojson.Safe.to_string receipt);
     check bool "says to answer it" true (String_util.contains_substring message "accept_dialog or dismiss_dialog")
   | other -> failf "a fill the dialog stopped was %s" (failure_kind other));
  reply := (fun _ -> refused "tab 1 is blocked on a JavaScript dialog; list the tabs to read it, and answer it with accept_dialog or dismiss_dialog before another step");
  check string "a blocked page" "before effect" (failure_kind (interact (Lane.Fill_node {target={document_id="d1";node_id="message"};text="hi"})))

(* The dialog scripts in node, against a stand-in for ego: one agent page,
   [open] the dialog it is blocked on, and [opening] the one the next click
   or page script opens. ego refuses page.evaluate while a dialog is open
   and stops waiting for one that opens a dialog, as 0.6.0.16 did. *)
let dialog_stand_in ~open_ ~opening ~opens_on ~canned = Printf.sprintf {js|
let open = %s;
const opening = %s;
const opensOn = %S;
const canned = %s;
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
const page = {
  spaceId: 51, label: "p1", targetId: "T1", openedBy: "agent",
  info: async () => { seen.push("info"); return open === null ? {url: "https://app.slack.com/", title: "Slack", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600} : {dialog: open}; },
  evaluate: async () => {
    seen.push("evaluate");
    if (open !== null) throw new Error("Runtime.evaluate cannot run while a JavaScript " + open.type + " dialog is open");
    if (opensOn === "evaluate") { open = opening; throw new Error("a JavaScript " + open.type + " dialog opened while Runtime.evaluate was running"); }
    return canned;
  },
  mouse: {
    move: async () => { seen.push("move"); },
    click: async (x, y, options) => { seen.push("click " + options.label); if (opensOn === "click") open = opening; return open === null ? {} : {dialog: open}; },
  },
  acceptDialog: async text => { seen.push(text === undefined ? "accept" : "accept " + text); if (open === null) return false; open = null; return true; },
  dismissDialog: async () => { seen.push("dismiss"); if (open === null) return false; open = null; return true; },
  goto: async () => { seen.push("goto"); },
  close: async () => { seen.push("close"); },
};
const taskSpace = async () => ({
  spaceId: 51, ownership: "agent",
  tabs: async () => [{label: "p1", page, openedBy: "agent", url: "https://app.slack.com/", title: "Slack", targetId: "T1", active: true}],
  page: () => page,
});
|js} (Yojson.Safe.to_string open_) (Yojson.Safe.to_string opening) opens_on (Yojson.Safe.to_string canned)

let test_dialog_scripts_in_node () =
  let scenario = ref (`Null, `Null, "") and output = ref "" and native_answer = ref None in
  let canned = function
    | "page.target" -> resolved
    | "page.pointer" -> page_summary
    | "page.input" -> in_page (obj ["action",str "fill"])
    | _ -> in_page (obj ["url",str observed_url]) in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | step ->
      let open_, opening, opens_on = !scenario in
      let answer = match !native_answer with
        | None -> ""
        | Some value -> "page.acceptDialog = page.dismissDialog = async () => " ^ value ^ ";\n" in
      output := in_node (dialog_stand_in ~open_ ~opening ~opens_on ~canned:(canned step) ^ answer ^ script);
      Ok !output in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
    | None -> fail "the stand-in did not say what it saw" in
  let act interaction = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=1;interaction})) in
  let interact action = dispatch peer Live.Page_interact (interact_args action) in
  let blocked detail = check bool ("refused as blocked: " ^ detail) true (String_util.contains_substring detail "is blocked on a JavaScript dialog") in
  let prompt = ego_dialog ~default:"def" "prompt" "name?" and alert = ego_dialog "alert" "saved" in
  scenario := (prompt, `Null, "");
  (match dispatch peer Live.Tabs_list (obj []) with
   | Ok rows ->
     let row=match Yojson.Safe.Util.to_list rows with [row] -> row | _ -> fail "expected one listed page" in
     check bool "bare inventory does not read an open dialog" true
       (field "dialogObservation" row=str "unobserved" && field "dialog" row=`Null);
     check bool "dialog inventory retains its native Page provenance" true
       (field "egoPage" row=obj ["label",str "p1";"targetId",str "T1";"openedBy",str "agent"])
   | Error _ -> fail "the listing failed");
  (match act (Lane.Action.Accept_dialog (Some "Vincent")) with
   | Ok receipt -> check string "the answer"
       {|{"inputReadiness":"command_settled","tabId":1,"action":"accept_dialog","answered":true,"dialogObservation":"unobserved"}|} (Yojson.Safe.to_string receipt)
   | other -> failf "the accept was %s" (failure_kind other));
  check (list string) "answered without a metadata prerequisite" ["accept Vincent"] (seen ());
  List.iter (fun value ->
    native_answer := Some value;
    match act Lane.Action.Dismiss_dialog with
    | Error (Live.Outcome_unknown _) -> ()
    | other -> failf "native non-boolean %s was %s" value (failure_kind other))
    ["undefined";"null";"1";"\"true\""];
  native_answer := Some "false";
  check string "native false refuses without success" "no dialog is open in this tab"
    (before_effect "a native false dialog answer" (act Lane.Action.Dismiss_dialog));
  native_answer := None;
  scenario := (`Null, `Null, "");
  check string "none open" "no dialog is open in this tab" (before_effect "a dismissal with none open" (act Lane.Action.Dismiss_dialog));
  check (list string) "native false is checked by the method" ["dismiss"] (seen ());
  scenario := (`Null, ego_dialog "confirm" "sure?", "click");
  (match interact (Lane.Click_node {document_id="d1";node_id="send"}) with
   | Ok receipt -> check string "the click and its dialog"
       {|{"inputReadiness":"release_uncertain","tabId":1,"action":"click","urlBefore":"https://app.slack.com/","url":"https://app.slack.com/","title":"Slack","dialog":{"type":"confirm","message":"sure?"}}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "a click that opened a dialog was %s" (failure_kind other));
  check (list string) "no page script after the dialog opened, and ego's click carried its label" ["info";"evaluate";"click MASC · agent · click";"info"] (seen ());
  scenario := (`Null, alert, "evaluate");
  (match interact (Lane.Fill_node {target={document_id="d1";node_id="message"};text="hi"}) with
   | Error (Live.Partial_failure {receipt; _}) -> check string "a fill the dialog stopped"
       {|{"inputReadiness":"release_uncertain","tabId":1,"action":"fill","url":"https://app.slack.com/","title":"Slack","dialog":{"type":"alert","message":"saved"}}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "a fill the dialog stopped was %s" (failure_kind other));
  check (list string) "read the dialog after the script stopped" ["info";"evaluate";"info"] (seen ());
  scenario := (alert, `Null, "");
  blocked (before_effect "a read of a blocked page" (dispatch peer Live.Page_read (obj ["tabId",`Int 1])));
  check (list string) "read nothing" ["info"] (seen ());
  blocked (before_effect "a move of a blocked page" (dispatch peer Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://example.test/"])));
  check (list string) "moved nothing" ["info"] (seen ());
  blocked (before_effect "a click on a blocked page" (interact (Lane.Click_at {point={x=0.5;y=0.5};viewport;button=Lane.Pointer.Primary})));
  check (list string) "clicked nothing" ["info"] (seen ());
  (match act Lane.Action.Close_tab with
   | Ok _ -> check (list string) "a blocked page still closes" ["close"] (seen ())
   | other -> failf "a close of a blocked page was %s" (failure_kind other))

(* The scripts that press in node, against a page that gives no answer to what
   [fails] names: a CDP touch event, ego's click or key, or the read after it. *)
let press_stand_in ~fails = Printf.sprintf {js|
const fails = %s;
const summary = %s;
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
const answer = what => { seen.push(what); if (fails.includes(what)) throw new Error(what + " was not answered"); return {}; };
let reads = 0;
const page = {
  info: async () => ({url: "https://app.slack.com/", title: "Slack", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
  evaluate: async () => { reads += 1; if (reads > 1) answer("read"); return summary; },
  cdp: async (method, {type}) => answer(type),
  mouse: {click: async () => answer("click")},
  keyboard: {press: async () => answer("key")},
};
const taskSpace = async () => ({
  spaceId: 51, ownership: "agent",
  tabs: async () => [{label: "p1", page, openedBy: "agent", url: "https://app.slack.com/", title: "Slack", targetId: "T1", active: true}],
  page: () => page,
});
|js} (Yojson.Safe.to_string (`List (List.map str fails))) (Yojson.Safe.to_string page_summary)

let test_the_press_scripts_answer_for_the_release_in_node () =
  let fails = ref [] and output = ref "" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | _ -> output := in_node (press_stand_in ~fails:!fails ^ script); Ok !output in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
    | None -> fail "the stand-in did not say what it saw" in
  let point = {Lane.Pointer.x=0.5;y=0.25} in
  let enter = match Lane.Keyboard.of_wire ~key:"Enter" ~modifiers:[] with
    | Ok key -> key | Error message -> fail message in
  let tap = Lane.Tap_at {point;viewport}
  and swipe = Lane.Swipe {from=point;to_={x=0.75;y=0.25};viewport;via=[];duration_ms=0}
  and click = Lane.Click_at {point;viewport;button=Lane.Pointer.Primary}
  and key = Lane.Press_key {document_id="d1";key=enter} in
  List.iter (fun (name, action, unanswered, events, outcome, word) ->
    fails := unanswered;
    let result = dispatch peer Live.Page_interact (interact_args action) in
    check string name outcome (failure_kind result);
    check (list string) (name ^ ": what the page was asked") events (seen ());
    check string (name ^ ": its word") word (reported_readiness peer result))
    [ "a tap", tap, [], ["touchStart";"touchEnd";"read"], "served", "command_settled";
      "a swipe that fails and is cancelled", swipe, ["touchMove"],
        ["touchStart";"touchMove";"touchCancel";"read"], "unknown", "command_settled";
      "a swipe whose cancel fails too", swipe, ["touchMove";"touchCancel"],
        ["touchStart";"touchMove";"touchCancel";"read"], "unknown", "release_uncertain";
      "a click before a page that cannot be read", click, ["read"], ["click";"read"], "unknown", "command_settled";
      "a click without an answer", click, ["click"], ["click";"read"], "unknown", "release_uncertain";
      "a key", key, [], ["key";"read"], "served", "command_settled" ]

let test_first_evaluation_timeout_preserves_unknown_native_receipt () =
  let module Wire=Masc.Browser_addon_wire in
  List.iter (fun (initial_url_fails,execution_stopped) ->
    let output=ref "" and native_calls=ref 0 and bounded_steps=ref [] in
    let shim=Printf.sprintf {js|
const seen = [];
const page = {
  url: async () => { seen.push('url');
    if (%s) throw Object.assign(new Error('native URL evaluation safety limit'), {
      code:'EGO_PAGE_EVALUATION_TIMED_OUT', timeoutMs:2500,
      executionStopped:%s, mayHaveLateEffects:true, pageResponsive:true
    });
    return 'https://app.slack.com/'; },
  info: async () => ({dialog:null}),
  waitForEvent: () => new Promise(() => {}),
  evaluate: async source => {
    seen.push('evaluate ' + source);
    throw Object.assign(new Error('native evaluation safety limit'), {
      code:'EGO_PAGE_EVALUATION_TIMED_OUT', timeoutMs:2500,
      executionStopped:%s, mayHaveLateEffects:true, pageResponsive:true
    });
  },
  waitForFunction: async () => { seen.push('unexpected following step'); throw new Error('must not continue'); },
  snapshot: async () => { seen.push('unexpected snapshot'); throw new Error('must not snapshot'); }
};
const taskSpace = async () => ({ownership:'agent',
  tabs:async () => [{label:'p1',targetId:'T1',openedBy:'agent'}],page:() => page});
|js} (string_of_bool initial_url_fails) (string_of_bool execution_stopped) (string_of_bool execution_stopped) in
    let run ~window_s script =
      let step=(sent_of ~window_s script).step in
      bounded_steps:=step :: !bounded_steps;
      match step with
      | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
      | "tabs.list" -> answered tabs
      | other -> failf "evaluation must use native runner, got %s" other in
    let run_native script =
      incr native_calls;
      check string "one native workflow" "page.native_workflow" (sent_of ~window_s:0. script).step;
      output:=in_node (shim ^ script ^ "\nconsole.log('evaluation-calls '+JSON.stringify(seen));");
      Ok !output in
    let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native ~now
        ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
      | Ok peer -> peer | Error detail -> fail detail in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let args=obj ["tabId",`Int 1;"expectedUrl",str "https://app.slack.com/";"maxChars",`Int 100;
      "steps",`List [obj ["method",str "evaluate";"source",str "document.title"];
        obj ["method",str "waitForFunction";"source",str "window.ready"]]] in
    let result=Peer.dispatch ~command_id:"first-evaluation-timeout" peer ~verb:Live.Page_native_workflow args in
    let receipt=match result with
      | Error (Live.Observed_failure {disposition;receipt;_}) ->
        check bool "disposition follows workflow progress, not native diagnostics" true
          (disposition=(if initial_url_fails then Live.Not_started else Live.Uncertain)); receipt
      | Ok _|Error (Live.Before_effect _|Partial_failure _|Outcome_unknown _) ->
        fail "first evaluation failure lost its validated native receipt or changed disposition" in
    let diagnostic=field "nativeError" (field "failure" receipt) in
    check string "native error code is available to the caller" "EGO_PAGE_EVALUATION_TIMED_OUT" (text (field "code" diagnostic));
    check int "SDK timeout is retained" 2500 (Yojson.Safe.Util.to_int (field "timeoutMs" diagnostic));
    check bool "executionStopped remains an observation" execution_stopped (Yojson.Safe.Util.to_bool (field "executionStopped" diagnostic));
    check bool "even stopped execution may have late effects" true (Yojson.Safe.Util.to_bool (field "mayHaveLateEffects" diagnostic));
    check bool "native Page responsiveness is retained" true (Yojson.Safe.Util.to_bool (field "pageResponsive" diagnostic));
    check bool "first effect progress is retained" (not initial_url_fails) (Yojson.Safe.Util.to_bool (field "effectStarted" receipt));
    check bool "no effect completed" true (field "completedEffect" receipt=`Bool false && field "completed" receipt=`List []);
    let payload=Live.payload result in
    check bool "diagnostic failure is not successful" true (field "ok" payload=`Bool false);
    check bool "only initial URL failure is marked not-started" true
      (field "effectPhase" payload=(if initial_url_fails then str "not_started" else `Null));
    check bool "model-facing data preserves the entire validated receipt" true (field "data" payload=receipt);
    let wire=Wire.reply_to_json (Wire.Issue_result (Ok (Lane.Answered payload))) in
    (match Wire.reply_of_json wire with
     | Ok (Wire.Issue_result (Ok (Lane.Answered restored))) ->
       check bool "worker wire preserves diagnostic data and effect disposition" true (restored=payload)
     | Ok _|Error _ -> fail "worker wire lost the native evaluation diagnostic");
    let prefix="evaluation-calls " in
    let calls=match List.filter (String.starts_with ~prefix) (String.split_on_char '\n' !output) with
      | [line] -> Yojson.Safe.from_string (after ~prefix line)
      | _ -> fail "missing native SDK stand-in calls" in
    check bool "failed evaluation executes once, with no following SDK step or snapshot" true
      (calls=`List (if initial_url_fails then [str "url"] else [str "url";str "evaluate document.title"]));
    check int "native workflow is never replayed" 1 !native_calls;
    check (list string) "bounded runner does not wrap native evaluation"
      ["space.open";"tabs.list"] (List.rev !bounded_steps)) [false,false;false,true;true,false;true,true]

let test_native_dialog_error_keeps_progress_and_wire_observation () =
  let module Wire=Masc.Browser_addon_wire in
  let module Input=Masc.Browser_ego_input in
  List.iter (fun (stage,prior) ->
    let output=ref "" and native_calls=ref 0 in
    let shim=Printf.sprintf {js|
const seen = [], stage = %S;
const dialog = {type:'prompt',message:'page text',defaultPrompt:'',
  url:'https://app.slack.com/',frameId:'F1',hasBrowserHandler:false};
const interrupt = () => { throw Object.assign(new Error('native dialog interruption'), {
  code:'EGO_PAGE_DIALOG_OPENED',method:'Runtime.evaluate',sessionId:'S1',dialog}); };
const page = {
  url: async () => {seen.push('url');if(stage==='initialUrl')interrupt();return 'https://app.slack.com/';},
  evaluate: async () => {seen.push('evaluate');interrupt();},
  click: async () => {seen.push('click');interrupt();},
  fill: async () => {seen.push('fill');return {};},
  info: async () => {seen.push('info');return {
    url:'https://app.slack.com/',title:'Slack',w:800,h:600,sx:0,sy:0,pw:800,ph:600};},
  waitForEvent: () => new Promise(() => {}),
  snapshot: async () => {seen.push('snapshot');return 'must not reach';}
};
const taskSpace = async () => ({ownership:'agent',
  tabs:async () => [{label:'p1',targetId:'T1',openedBy:'agent'}],page:()=>page});
|js} stage in
    let run ~window_s script = match (sent_of ~window_s script).step with
      | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
      | "tabs.list" -> answered tabs
      | step -> failf "unexpected bounded runner step %s" step in
    let run_native script =
      incr native_calls;
      output:=in_node (shim ^ script ^ "\nconsole.log('dialog-calls '+JSON.stringify(seen));");
      Ok !output in
    let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native ~now
        ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
      | Ok peer -> peer | Error detail -> fail detail in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let action=if stage="click" then obj ["method",str "click";"selector",str "#interrupt"]
      else obj ["method",str "evaluate";"source",str "window.operation()"] in
    let prefix=if prior then [obj ["method",str "fill";"selector",str "#editor";"text",str "changed"]] else [] in
    let args=obj ["tabId",`Int 1;"expectedUrl",str "https://app.slack.com/";"maxChars",`Int 100;
      "steps",`List (prefix @ [action;obj ["method",str "fill";"selector",str "#never";"text",str "must not run"]])] in
    let result=Peer.dispatch ~command_id:"native-dialog-error" peer ~verb:Live.Page_native_workflow args in
    let receipt=match result with
      | Error (Live.Partial_failure {receipt;_}) when prior -> receipt
      | Error (Live.Observed_failure {disposition;receipt;_}) when not prior ->
        check bool "native metadata does not change failed progress" true
          (disposition=(if stage="initialUrl" then Live.Not_started else Live.Uncertain)); receipt
      | Ok _|Error (Live.Before_effect _|Partial_failure _|Outcome_unknown _|Observed_failure _) ->
        fail "native dialog failure lost its observation or changed disposition" in
    let native=field "nativeError" (field "failure" receipt) in
    check string "native code retained" "EGO_PAGE_DIALOG_OPENED" (text (field "code" native));
    check string "native method retained" "Runtime.evaluate" (text (field "method" native));
    check string "native session retained" "S1" (text (field "sessionId" native));
    check bool "raw prompt fields and false handler flag retained" true (field "dialog" native=
      obj ["type",str "prompt";"message",str "page text";"defaultPrompt",str "";
        "url",str "https://app.slack.com/";"frameId",str "F1";"hasBrowserHandler",`Bool false]);
    check bool "completed prefix remains exact" true
      (List.length (Yojson.Safe.Util.to_list (field "completed" receipt))=(if prior then 1 else 0));
    check bool "completed effect follows prefix only" true (field "completedEffect" receipt=`Bool prior);
    (match Peer.input_status peer with
     | Input.Ready Input.Command_settled when stage<>"click" -> ()
     | Input.Uncertain pending when stage="click" ->
       check string "interrupted holding command stays pending" "native-dialog-error" pending.command_id
     | Input.Ready _|Input.Uncertain _ -> fail "dialog diagnostics changed input readiness");
    let payload=Live.payload result in
    check bool "model-facing failure retains the complete receipt" true (field "data" payload=receipt && field "ok" payload=`Bool false);
    let wire=Wire.reply_to_json (Wire.Issue_result (Ok (Lane.Answered payload))) in
    (match Wire.reply_of_json wire with
     | Ok (Wire.Issue_result (Ok (Lane.Answered restored))) -> check bool "worker wire retains full observation" true (restored=payload)
     | Ok _|Error _ -> fail "worker wire lost native dialog observation");
    let prefix="dialog-calls " in
    let calls=match List.filter (String.starts_with ~prefix) (String.split_on_char '\n' !output) with
      | [line] -> Yojson.Safe.from_string (after ~prefix line)
      | _ -> fail "missing SDK stand-in call receipt" in
    check bool "no follow-up read, step or replay after interruption" true
      (calls=`List (List.map str (["info"] @ (if stage="initialUrl" then ["url"]
        else ["url"] @ (if prior then ["fill"] else []) @ [stage]))));
    check int "one workflow dispatch" 1 !native_calls)
    ["initialUrl",false;"evaluate",false;"evaluate",true;"click",false]

let test_malformed_native_dialog_error_stays_unknown () =
  let dialog_fields=["type",str "alert";"message",str "page text"] in
  let dialog=obj dialog_fields in
  let diagnostic dialog=obj ["code",str "EGO_PAGE_DIALOG_OPENED";"method",str "Runtime.evaluate";
    "sessionId",str "S1";"dialog",dialog] in
  let malformed=[`Null;obj [];obj ["type",str "future";"message",str "page text"];
    obj ["type",str "alert";"message",`Null];
    obj ["type",str "alert";"message",str "page text";"message",str "duplicate"]]
    @ List.map (fun (key,value) -> obj ((key,value)::dialog_fields))
      ["defaultPrompt",`Null;"url",`Bool true;"frameId",`Int 1;"hasBrowserHandler",str "false";"unknown",str "value"] in
  List.iter (fun native ->
    let calls=ref 0 in
    let peer=opened (fun sent -> match sent.step with
      | "tabs.list" -> answered tabs
      | "page.native_workflow" -> incr calls; answered (obj ["completed",`List [];"effectStarted",`Bool true;
          "completedEffect",`Bool false;"inputReleased",`Bool true;
          "failure",obj ["index",`Int 0;"method",str "evaluate";"message",str "native dialog error";"nativeError",native]])
      | step -> failf "unexpected step %s" step) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let result=dispatch peer Live.Page_native_workflow (obj ["tabId",`Int 1;
      "expectedUrl",str "https://app.slack.com/";"maxChars",`Int 100;
      "steps",`List [obj ["method",str "evaluate";"source",str "window.operation()"]]]) in
    (match result with
     | Error (Live.Outcome_unknown _) -> ()
     | Ok _|Error (Live.Before_effect _|Live.Partial_failure _|Live.Observed_failure _) ->
       fail "malformed native dialog evidence was accepted");
    check int "malformed reply never replays the workflow" 1 !calls)
    (List.map diagnostic malformed @ [obj ["code",str "EGO_PAGE_DIALOG_OPENED";"dialog",dialog];
      obj ["code",str "EGO_PAGE_DIALOG_OPENED";"method",`Null;"sessionId",str "S1";"dialog",dialog]])

let test_takeover_receipt_and_native_runner_preserve_pending_input () =
  let module Takeover=Masc.Browser_ego_takeover in
  let raw page=obj ["spaceId",`Int 51;"spaceName",str "Renamed Space";"page",page] in
  let managed=obj ["label",str "p1";"targetId",str "T1";"openedBy",str "agent"] in
  let unmanaged=obj ["label",`Null;"targetId",str "TU";"openedBy",str "unknown"] in
  List.iter (fun page->match Takeover.decode ~expected_id:51 (raw page) with
    | Ok receipt->check string "takeover decoder preserves observed Space name" "Renamed Space" receipt.space.name;
      check bool "takeover decoder preserves exact boundary identity" true
        (Option.map Masc.Browser_surface.ego_page_to_json receipt.page=(if page=`Null then None else Some page))
    | Error detail->fail detail) [`Null;managed;unmanaged];
  let malformed=[`Null;obj [];obj ["spaceId",`Int 52;"spaceName",str "Space";"page",managed];
    obj ["spaceId",`Int 51;"spaceName",str " ";"page",managed];
    obj ["spaceId",`Int 51;"spaceName",str "Space";"page",managed;"page",unmanaged];
    obj ["spaceId",`Int 51;"spaceName",str "Space";"page",managed;"active",str "p1"];
    raw (`Bool false);raw (obj []);
    raw (obj ["label",`Null;"targetId",str " ";"openedBy",str "unknown"]);
    raw (obj ["label",str "p1";"targetId",str "T1";"openedBy",str "user"]);
    raw (obj ["label",str "p1";"targetId",str "T1";"openedBy",str "agent";"openedBy",str "unknown"])] in
  List.iter (fun value->check bool "malformed takeover receipts cannot manufacture a boundary Page" true
    (Result.is_error (Takeover.decode ~expected_id:51 value))) malformed;
  let native_calls=ref 0 and bounded_calls=ref 0 and mode=ref `Node in
  let run ~window_s script =
    incr bounded_calls;
    match (sent_of ~window_s script).step with
    | "space.open"->answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list"->answered tabs
    | step->failf "takeover escaped the native runner into bounded %s" step in
  let run_native script = match (sent_of ~window_s:0. script).step with
    | "page.native_workflow"->Error (Peer.Unobserved "lost original holding input")
    | "space.take_over"->
      incr native_calls;
      (match !mode with
       | `Node->Ok (in_node (control_stand_in ~ownership:"agentDelegatedToUser"
           ~user_page:"({spaceId:51,targetId:'TU',label:null,openedBy:'unknown'})" ^ script))
       | `Receipt value->answered value
       | `Lost->Error (Peer.Unobserved "takeover effect ran but response was lost"))
    | step->failf "unexpected native step %s" step in
  let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
    | Ok peer->peer | Error detail->fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let input=obj ["tabId",`Int 1;"expectedUrl",str "https://app.slack.com/";"maxChars",`Int 100;
    "steps",`List [obj ["method",str "click";"selector",str "#held"]]] in
  check string "original holding input becomes uncertain" "unknown"
    (failure_kind (Peer.dispatch ~command_id:"original-before-takeover" peer ~verb:Live.Page_native_workflow input));
  let pending=Peer.input_status peer in
  check bool "original pending input was recorded" true
    (match pending with Masc.Browser_ego_input.Uncertain value->value.command_id="original-before-takeover"
      | Ready _->false);
  let take ()=dispatch peer Live.Page_act (act_args (Lane.Action.Control Lane.Action.Take_over)) in
  let before= !bounded_calls in
  let taken=match take () with Ok value->value|Error _->fail "actual Node takeover wrapper failed" in
  check bool "native wrapper preserves unmanaged provenance" true (field "egoPage" taken=unmanaged);
  check bool "native takeover does not clear original pending input" true (Peer.input_status peer=pending);
  List.iter (fun value->mode:=`Receipt value;
    check string "invalid native DTO is an uncertain effect" "unknown" (failure_kind (take ()));
    check bool "invalid takeover does not change input readiness" true (Peer.input_status peer=pending)) malformed;
  mode:=`Lost;
  check string "lost native takeover is never replay permission" "unknown" (failure_kind (take ()));
  check bool "lost takeover retains the original pending generation" true (Peer.input_status peer=pending);
  check int "each explicit takeover uses the native runner exactly once" (List.length malformed+2) !native_calls;
  check int "takeover never installs a host deadline runner" before !bounded_calls

let test_native_workflow_pointer_ownership () =
  List.iter (fun (method_,fields) -> List.iter (fun mode ->
    let issued=ref 0 in
    let peer=opened (fun sent -> match sent.step with
      | "tabs.list" -> answered tabs
      | "page.native_workflow" ->
        incr issued;
        if !issued=1 then match mode with
          | `Lost -> Error (Peer.Unobserved "lost native workflow result")
          | `Before -> answered (obj ["completed",`List [];"effectStarted",`Bool false;
              "completedEffect",`Bool false;"inputReleased",`Bool true;
              "failure",obj ["index",`Int 0;"method",str "inputPreflight";"message",str "selector absent"]])
          | `Unreleased|`Contradicted -> answered (obj ["completed",`List [];"effectStarted",`Bool true;
              "completedEffect",`Bool false;"inputReleased",`Bool (mode=`Contradicted);
              "failure",obj ["index",`Int 0;"method",str method_;"message",str "SDK failed"]])
          | `Snapshot_failed -> answered (obj ["completed",`List [obj ["index",`Int 0;"method",str method_;"receipt",obj []]];
              "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool true;
              "failure",obj ["index",`Int 1;"method",str "snapshot";"message",str "snapshot failed"]])
          | `Unproven|`Proven -> answered (obj ["completed",`List [obj ["index",`Int 0;"method",str method_;
                "receipt",(if mode=`Proven then obj [] else `Null)]];
              "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool true;"failure",`Null;
              "urlBefore",str "https://app.slack.com/";"url",str "https://app.slack.com/";"title",str "Slack";
              "snapshot",str "root";"chars",`Int 4;"truncated",`Bool false])
        else answered (obj ["completed",`List [];"effectStarted",`Bool false;"completedEffect",`Bool false;
          "inputReleased",`Bool true;"failure",`Null;"urlBefore",str "https://app.slack.com/";
          "url",str "https://app.slack.com/";"title",str "Slack";"snapshot",str "root";"chars",`Int 4;"truncated",`Bool false])
      | other -> failf "unexpected workflow fixture step %s" other) in
    ignore (dispatch peer Live.Tabs_list (obj []));
    let call steps=dispatch peer Live.Page_native_workflow (obj ["tabId",`Int 1;
      "expectedUrl",str "https://app.slack.com/";"maxChars",`Int 1000;"steps",`List steps]) in
    let first=call [obj (("method",str method_)::fields)] in
    (match mode,first with
     | `Before,Error (Live.Before_effect _)
     | (`Lost|`Unreleased|`Contradicted|`Unproven),Error (Live.Outcome_unknown _ | Live.Observed_failure {disposition=Live.Uncertain;_})
     | `Snapshot_failed,Error (Live.Partial_failure _)
     | `Proven,Ok _ -> ()
     | (`Before|`Lost|`Unreleased|`Contradicted|`Unproven|`Proven|`Snapshot_failed),
       (Ok _|Error (Live.Before_effect _|Live.Partial_failure _|Live.Outcome_unknown _|Live.Observed_failure {disposition=(Live.Not_started|Live.Uncertain);_})) ->
       fail "workflow input result changed its effect classification");
    (match mode,call [] with
     | (`Proven|`Before|`Snapshot_failed),Ok value ->
       check int "a settled or never-started input is followed by the next original request" 2 !issued;
       check string "the next request reports command settlement" "command_settled" (text (field "inputReadiness" value))
     | (`Lost|`Unreleased|`Contradicted|`Unproven),Ok value ->
       check int "an unknown release is followed by the next original request" 2 !issued;
       check string "the next request reports release as uncertain" "release_uncertain" (text (field "inputReadiness" value))
     | (`Lost|`Unreleased|`Contradicted|`Unproven|`Proven|`Before|`Snapshot_failed),Error _ ->
       fail "the next workflow after a holding workflow was not served");
    ignore (dispatch peer Live.Tabs_list (obj [])))
      ([`Lost;`Unreleased;`Contradicted;`Unproven] @ (if method_="press" then [`Before] else [])
        @ [`Proven;`Snapshot_failed]))
    ["dragAndDrop",["selector",str "#source";"destination",str "#target"];
     "click",["selector",str "#source"];
     "dblclick",["selector",str "#source"];
     "mouse.click",["x",`Int 10;"y",`Int 20];
     "press",["selector",str "#editor";"key",str "ControlOrMeta+Enter"];
     "keyboard.press",["key",str "ControlOrMeta+Enter"];
     "keyboard.paste",["text",str "x"]]

(* A workflow whose holding step is never reached held nothing. It must not turn an earlier
   uncertain release into a settled command. *)
let test_a_workflow_that_never_held_input_keeps_the_previous_readiness () =
  let module Input=Masc.Browser_ego_input in
  let issued=ref 0 in
  let peer=opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.native_workflow" ->
      incr issued;
      let failed method_ ~released = answered (obj ["completed",`List [];"effectStarted",`Bool true;
        "completedEffect",`Bool false;"inputReleased",`Bool released;
        "failure",obj ["index",`Int 0;"method",str method_;"message",str "SDK failed"]]) in
      if !issued=1 then failed "keyboard.press" ~released:false
      else if !issued=2 then failed "fill" ~released:true
      else if !issued=3 then answered (obj [
        "completed",`List [obj ["index",`Int 0;"method",str "keyboard.insertText";"receipt",`Null]];
        "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool true;"failure",`Null;
        "urlBefore",str observed_url;"url",str observed_url;"title",str "Slack";
        "snapshot",str "root";"chars",`Int 4;"truncated",`Bool false])
      else Error (Peer.Unstarted "no node here")
    | other -> failf "unexpected workflow fixture step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let call steps=dispatch peer Live.Page_native_workflow (obj ["tabId",`Int 1;
    "expectedUrl",str "https://app.slack.com/";"maxChars",`Int 1000;"steps",`List steps]) in
  check string "a supported key press that never returned is unknown" "unknown"
    (failure_kind (call [obj ["method",str "keyboard.press";"key",str "Enter"]]));
  let pending=match Peer.input_status peer with Input.Uncertain pending -> pending
    | Ready _ -> fail "the key press did not hold the input" in
  let earlier=Input.Ready (Input.Release_uncertain pending) in
  check string "a fill that fails before the click is unknown" "unknown"
    (failure_kind (call [obj ["method",str "fill";"selector",str "#editor";"text",str "x"];
      obj ["method",str "click";"selector",str "#send"]]));
  check int "the second workflow ran" 2 !issued;
  check bool "a workflow that never held input restores the earlier uncertain release" true (Peer.input_status peer=earlier);
  check string "insertText completes without acquiring holding-input ownership" "served"
    (failure_kind (call [obj ["method",str "keyboard.insertText";"text",str "literal"]]));
  check int "the nonholding insertion was dispatched once" 3 !issued;
  check bool "insertText keeps the earlier uncertain release without manufacturing release proof" true
    (Peer.input_status peer=earlier);
  check string "a script that never started is refused before any effect" "before effect"
    (failure_kind (call [obj ["method",str "click";"selector",str "#send"]]));
  check int "the fourth workflow was asked for" 4 !issued;
  check bool "a script that never started keeps the earlier uncertain release" true (Peer.input_status peer=earlier)

let test_dialog_interrupted_workflow_stays_uncertain_until_a_new_click_settles () =
  let module Input=Masc.Browser_ego_input in
  let answer label = function
    | Ok value -> value
    | Error _ as result -> failf "%s: %s" label (failure_kind result) in
  let issued=ref 0 and scripts=ref 0 and input_commands=ref [] and recovery_peer=ref None in
  let dialog=ego_dialog "alert" "check" in
  let dialog_reply=ref (answered (obj ["answered",`Bool true])) in
  let completed steps ~has_effect ~snapshot = answered (obj [
    "completed",`List steps;"effectStarted",`Bool has_effect;"completedEffect",`Bool has_effect;
    "inputReleased",`Bool true;"failure",`Null;"urlBefore",str "https://app.slack.com/";
    "url",str "https://app.slack.com/";"title",str "Slack";"snapshot",str snapshot;
    "chars",`Int (String.length snapshot);"truncated",`Bool false]) in
  let peer=opened (fun sent -> incr scripts;match sent.step with
    | "tabs.list" -> answered tabs
    | "page.dialog" -> !dialog_reply
    | "page.context" -> failed "CDP request timed out: Runtime.evaluate"
    | "page.native_workflow" ->
      incr issued;
      check bool "recovery workflows stay in the original Space/Page" true
        (sent.space=`Int 51 && field "tabId" sent.args=`Int 1 && field "label" sent.args=str "p1");
      let steps=Yojson.Safe.Util.to_list (field "steps" sent.args) in
      (match steps with
       | [] -> completed [] ~has_effect:false ~snapshot:"root"
       | [step] when field "method" step=str "click" ->
         let selector=text (field "selector" step) in
         let peer=match !recovery_peer with Some peer -> peer | None -> fail "recovery Peer is not bound" in
         let pending=match Peer.input_status peer with Input.Uncertain pending -> pending
           | Ready _ -> fail "nonempty workflow did not acquire input ownership" in
         check bool "the running click holds the original tab's input" true
           (pending.page_label="p1");
         input_commands := (pending.command_id,selector) :: !input_commands;
         (match selector with
          | "#dialog" -> answered (obj [
              "completed",`List [obj ["index",`Int 0;"method",str "click";"receipt",obj ["dialog",dialog]]];
              "effectStarted",`Bool true;"completedEffect",`Bool true;"inputReleased",`Bool false;
              "failure",obj ["index",`Int 0;"method",str "click";"message",str "answer dialog";"dialog",dialog]])
          | "#continue" -> completed [obj ["index",`Int 0;"method",str "click";"receipt",obj []]]
              ~has_effect:true ~snapshot:"root\n  button Continue"
          | _ -> failf "unexpected recovery click %s" selector)
       | _ -> fail "unexpected recovery workflow steps")
    | other -> failf "unexpected recovery fixture step %s" other) in
  recovery_peer := Some peer;
  ignore (dispatch peer Live.Tabs_list (obj []));
  let args steps=obj ["tabId",`Int 1;"expectedUrl",str "https://app.slack.com/";"maxChars",`Int 1000;"steps",`List steps] in
  let first=Peer.dispatch ~command_id:"original-input-command" peer ~verb:Live.Page_native_workflow
    (args [obj ["method",str "click";"selector",str "#dialog"]]) in
  check string "dialog retains partial effect" "partial" (failure_kind first);
  (match first with
   | Error (Live.Partial_failure {receipt; _}) ->
     check string "a partial receipt written while input is pending says so" "release_uncertain"
       Yojson.Safe.Util.(receipt |> member "inputReadiness" |> to_string)
   | Ok _ | Error (Live.Before_effect _ | Live.Outcome_unknown _ | Live.Observed_failure _) -> fail "the dialog lost its partial receipt");
  let pending=match Peer.input_status peer with Input.Uncertain pending -> pending
    | Ready _ -> fail "dialog lost its pending input" in
  check string "pending input names original command" "original-input-command" pending.command_id;
  let accepted=answer "answer dialog" (dispatch peer Live.Page_act (Lane.Action.to_json
    (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Accept_dialog None}))) in
  check string "a result read while input is pending says so" "release_uncertain"
    Yojson.Safe.Util.(accepted |> member "inputReadiness" |> to_string);
  check bool "native true leaves the exact pending generation untouched" true (Peer.input_status peer=Input.Uncertain pending);
  List.iter (fun response ->
    dialog_reply := response;
    ignore (dispatch peer Live.Page_act (Lane.Action.to_json
      (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Dismiss_dialog})));
    check bool "false, malformed and lost dialog answers preserve exact pending" true (Peer.input_status peer=Input.Uncertain pending))
    [refused "no dialog is open in this tab";answered (obj ["answered",`Null]);failed "Target closed"];
  ignore (before_effect "unavailable dialog metadata" (dispatch peer Live.Page_context
    (obj ["tabId",`Int 1;"mode",str "dialog"])));
  check bool "failed native read preserves exact pending" true (Peer.input_status peer=Input.Uncertain pending);
  let observed=answer "an observation workflow while release is uncertain" (dispatch peer Live.Page_native_workflow (args [])) in
  check string "the observation reports release as uncertain" "release_uncertain"
    Yojson.Safe.Util.(observed |> member "inputReadiness" |> to_string);
  check bool "an observation workflow leaves the exact pending generation" true (Peer.input_status peer=Input.Uncertain pending);
  let continued=answer "new click while release is uncertain"
    (Peer.dispatch ~command_id:"continued-input-command" peer ~verb:Live.Page_native_workflow
      (args [obj ["method",str "click";"selector",str "#continue"]])) in
  check bool "the new click returns complete native input settlement" true
    (field "completed" continued=`List [obj ["index",`Int 0;"method",str "click";"receipt",obj []]]
      && field "effectStarted" continued=`Bool true && field "completedEffect" continued=`Bool true
      && field "inputReleased" continued=`Bool true && field "failure" continued=`Null
      && field "snapshot" continued=str "root\n  button Continue");
  check bool "the new click's receipt settles input" true
    (Peer.input_status peer=Input.Ready Input.Command_settled
      && field "inputReadiness" continued=str "command_settled");
  check (list (pair string string)) "original click is never replayed; the new command clicks once"
    ["original-input-command","#dialog";"continued-input-command","#continue"] (List.rev !input_commands);
  check int "only original, empty observation and new input workflows were issued" 3 !issued

let test_explicit_completion_is_terminal_and_never_replayed () =
  let scenario reply keep =
    let calls=ref 0 in
    let run ~window_s script = let sent=sent_of ~window_s script in
      match sent.step with
      | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
      | "space.finish" -> incr calls; reply sent
      | other -> failf "unexpected post-completion SDK call %s" other in
    let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
        ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
      | Ok peer -> peer | Error detail -> fail detail in
    check bool "active Space cannot justify retirement deletion" true (Result.is_error (Peer.retirement_settlement peer));
    let args=Browser_lane.Action.to_json (Control (Finish_space keep)) in
    let first=dispatch peer Live.Page_act args in
    ignore (before_effect "a second end" (dispatch peer Live.Page_act args));
    check int "finish dispatched exactly once" 1 !calls;
    ignore (before_effect "former Page work" (dispatch peer Live.Tabs_list (obj [])));
    ignore (before_effect "takeover after completion" (dispatch peer Live.Page_act (obj ["action",str "take_over"])));
    ignore (before_effect "the browser listing after completion" (dispatch peer Live.Page_act (obj ["action",str "list_spaces"])));
    peer,first in
  let receipt ?(closed=true) ?(kept=[]) ?(removed=[]) ()=obj ["spaceId",`Int 51;"closedSpace",`Bool closed;
    "keptManagedLabels",`List (List.map str kept);"closedManagedLabels",`List (List.map str removed);"preservedUnmanagedCount",`Int 0] in
  let peer,first=scenario (fun sent ->
    check bool "empty retention forwarded to native SDK" true (field "keep" sent.args=`List []);
    answered (receipt ())) (Keep_labels []) in
  check bool "a confirmed end is answered" true (Result.is_ok first);
  check bool "confirmed closure settles files" true (Peer.retirement_settlement peer=Ok ());
  let peer,first=scenario (fun _ -> answered (receipt ~closed:false ~kept:["p2"] ())) (Keep_labels ["p2"]) in
  check bool "an end that keeps a Page is answered" true (Result.is_ok first);
  check bool "retained native tabs preserve file ownership" true (Result.is_error (Peer.retirement_settlement peer));
  List.iter (fun kept ->
    let peer,first=scenario (fun sent ->
      check bool "all is forwarded as native literal" true (field "keep" sent.args=str "all");
      answered (receipt ~closed:false ~kept ())) Keep_all in
    check bool "all is answered, even without managed Pages" true (Result.is_ok first);
    check bool "all retains Space-backed file ownership" true (Result.is_error (Peer.retirement_settlement peer)))
    [[];["p2";"p3"]];
  List.iter (fun value ->
    let peer,first=scenario (fun _ -> answered value) Keep_all in
    check bool "all cannot confirm closure or closed managed Pages" true
      (match first with Error (Live.Outcome_unknown _) -> true | _ -> false);
    check bool "invalid all receipt preserves files" true (Result.is_error (Peer.retirement_settlement peer)))
    [receipt ();receipt ~closed:false ~removed:["p1"] ()];
  let peer,first=scenario (fun _ -> Error (Peer.Unobserved "lost all completion")) Keep_all in
  check bool "lost all completion is unknown" true
    (match first with Error (Live.Outcome_unknown _) -> true | _ -> false);
  check bool "lost all completion preserves files" true (Result.is_error (Peer.retirement_settlement peer));
  List.iter (fun reply ->
    let peer,first=scenario reply (Keep_labels []) in
    check bool "lost or invalid completion is unknown" true (match first with Error (Live.Outcome_unknown _ | Live.Observed_failure {disposition=Live.Uncertain;_}) -> true | _ -> false);
    check bool "unknown completion preserves files" true (Result.is_error (Peer.retirement_settlement peer)))
    [(fun _ -> Error (Peer.Unobserved "lost completion"));(fun _ -> answered `Null);
     (fun _ -> answered (obj ["spaceId",`Int 999;"closedSpace",`Bool true;"keptManagedLabels",`List [];
       "closedManagedLabels",`List [];"preservedUnmanagedCount",`Int 0]))]

let test_loading_recovery_receipt_requires_original_page () =
  let fields = ["spaceId",`Int 51;"label",str "p1";"targetId",str "T1";
    "openedBy",str "agent";"method",str "Page.stopLoading";"returned",`Bool true] in
  let decode value = Masc.Browser_ego_recovery.receipt ~space_id:51 ~tab_id:1 ~label:"p1" value in
  check bool "native command-return acknowledgement is accepted" true (Result.is_ok (decode (obj fields)));
  List.iter (fun (key,value) ->
    check bool ("invalid " ^ key ^ " is never a recovery acknowledgement") true
      (Result.is_error (decode (obj ((key,value)::List.remove_assoc key fields)))))
    ["spaceId",`Int 99;"label",str "p2";"targetId",str "";"openedBy",str "user";
     "method",str "DOM.setFileInputFiles";"returned",`Bool false];
  List.iter (fun invalid ->
    check bool "missing, duplicate, or invented state is not a native acknowledgement" true
      (Result.is_error (decode invalid)))
    [obj (List.remove_assoc "targetId" fields);obj (("spaceId",`Int 51)::fields);
     obj (("ready",`Bool true)::fields)]

let test_loading_recovery_preserves_original_input_hold () =
  let calls = ref 0 and original_calls = ref 0 in
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.target_input" ->
      incr original_calls;
      check string "the original native input holds a drag" "drag_to" (text (field "action" sent.args));
      Error (Peer.Unobserved "original drag result lost")
    | "page.stop_loading" ->
      incr calls;
      check string "recovery stays on the original managed Page" "p1" (text (field "label" sent.args));
      answered (obj ["spaceId",`Int 51;"label",str "p1";"targetId",str "T1";
        "openedBy",str "agent";"method",str "Page.stopLoading";"returned",`Bool true])
    | other -> failf "recovery must not require an observation: %s" other) in
  let mail = tab_number peer "T9" in
  let original = Peer.dispatch ~command_id:"original-lost-drag" peer ~verb:Live.Page_interact
    (interact_args (Lane.Drag_to {source="#source";destination="#destination"})) in
  check string "the original holding input has an unknown outcome" "unknown" (failure_kind original);
  check int "the original holding input reached native exactly once" 1 !original_calls;
  let pending = Peer.input_status peer in
  check bool "fixture retains the original lost input generation" true
    (match pending with Masc.Browser_ego_input.Uncertain value -> value.command_id="original-lost-drag"
     | Ready _ -> false);
  let action tab_id = obj ["action",str "stop_loading";"tabId",`Int tab_id] in
  (match dispatch peer Live.Page_act (action 1) with
   | Ok receipt ->
     check string "native return is acknowledged" "Page.stopLoading" (text (field "method" receipt));
     check string "recovery does not release input" "release_uncertain" (text (field "inputReadiness" receipt));
     check bool "no URL or document readiness is invented" true
       (field "url" receipt=`Null && field "ready" receipt=`Null)
   | other -> failf "loading recovery did not run: %s" (failure_kind other));
  check bool "recovery leaves the pending generation unchanged" true (Peer.input_status peer=pending);
  List.iter (fun tab_id -> ignore (before_effect "foreign or unmanaged recovery"
      (dispatch peer Live.Page_act (action tab_id)))) [mail;99];
  check int "only one native recovery call was sent" 1 !calls;
  check bool "URL and caller CDP arguments cannot enter recovery" true
    (List.for_all (fun (key,value) -> Result.is_error (Lane.Action.parse
      (obj ["action",str "stop_loading";"tabId",`Int 1;key,value])))
      ["expectedUrl",str "https://example.test/";"method",str "DOM.setFileInputFiles";
       "params",obj ["files",`List [str "/host/private"]]])

let suites =
  [ ( "input and dialogs"
    , [ test_case "loading recovery requires the original native Page acknowledgement" `Quick test_loading_recovery_receipt_requires_original_page
      ; test_case "loading recovery keeps exact Page authority and unknown input" `Quick test_loading_recovery_preserves_original_input_hold
      ; test_case "first evaluation timeout preserves unknown native receipt" `Quick test_first_evaluation_timeout_preserves_unknown_native_receipt
      ; test_case "native dialog errors retain progress and wire observation" `Quick test_native_dialog_error_keeps_progress_and_wire_observation
      ; test_case "malformed native dialog errors stay unknown" `Quick test_malformed_native_dialog_error_stays_unknown
      ; test_case "takeover receipts and native runner preserve pending input" `Quick test_takeover_receipt_and_native_runner_preserve_pending_input
      ; test_case "a selector drag with a lost receipt stays pending" `Quick test_a_selector_drag_with_a_lost_receipt_stays_pending
      ; test_case "a malformed later raw workflow step prevents every earlier effect" `Quick test_invalid_workflow_is_refused_before_any_step
      ; test_case "raw typing settles only its exact native window" `Quick test_raw_type_settles_only_its_exact_native_window
      ; test_case "raw typing preserves pending for a lost reply or private failure" `Quick test_raw_type_lost_and_private_failures_remain_pending
      ; test_case "raw typing retains only strict native diagnostics" `Quick test_raw_type_retains_only_strict_native_diagnostics
      ; test_case "workflow raw context uses actual pending and safe public progress" `Quick test_workflow_raw_context_is_bound_to_its_actual_pending
      ; test_case "target gestures settle only from their declared receipt" `Quick test_a_target_gesture_settles_only_from_the_receipt_it_returns
      ; test_case "target dialog keeps release uncertain until a clean receipt" `Quick test_target_dialog_keeps_release_uncertain_until_a_clean_receipt
      ; test_case "a gesture refused before its press keeps input" `Quick test_a_gesture_refused_before_its_press_keeps_input
      ; test_case "every command that presses says how it ended" `Quick test_every_press_says_how_it_ended
      ; test_case "every answer carries the input state" `Quick test_every_answer_carries_the_input_state
      ; test_case "a dialog-interrupted workflow stays uncertain until a new click settles, without replay" `Quick test_dialog_interrupted_workflow_stays_uncertain_until_a_new_click_settles
      ; test_case "native workflows retain input ownership after a lost result" `Quick test_native_workflow_pointer_ownership
      ; test_case "a workflow that never held input keeps the previous readiness" `Quick test_a_workflow_that_never_held_input_keeps_the_previous_readiness
      ; test_case "chooser upload runs after uncertain input release" `Quick test_chooser_upload_runs_after_uncertain_pointer_release
      ; test_case "explicit completion is terminal and never replayed" `Quick test_explicit_completion_is_terminal_and_never_replayed
      ; test_case "taps and swipes are CDP touch events on the page" `Quick test_touch_is_cdp_touch_on_the_page
      ; test_case "effects answer what happened" `Quick test_effects_answer_what_happened
      ; test_case "an emulation call that threw is not told as nothing done" `Quick test_an_emulation_call_that_threw_is_not_told_as_nothing_done
      ; test_case "dialog inventory and answers do not require info" `Quick test_dialog_inventory_and_answers_do_not_require_info
      ; test_case "an input that opens a dialog answers with it" `Quick test_an_input_that_opens_a_dialog_answers_with_it
      ; test_case "the dialog scripts run against a stand-in in node" `Quick test_dialog_scripts_in_node
      ; test_case "the scripts that press answer for the release in node" `Quick test_the_press_scripts_answer_for_the_release_in_node
      ; test_case "a snapshot target is found by ego and checked first" `Quick test_a_snapshot_target_is_found_by_ego_and_checked_first
      ; test_case "scene input preserves shared identity checks" `Quick test_input_acts_through_the_shared_page_scripts
      ; test_case "selectors use ego SDK" `Quick test_selector_input_uses_ego_sdk
      ] )
  ]
