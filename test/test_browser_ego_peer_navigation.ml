open Alcotest
open Test_browser_ego_peer_fixture

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Lane = Browser_lane

(* Every script the peer hands to ego parses as the ES module ego runs. *)
let test_the_scripts_parse_as_modules () =
  let scripts = ref [] in
  let directory = capture_directory () in
  let enter=match Lane.Keyboard.of_wire ~key:"Enter" ~modifiers:[] with
    | Ok key -> key | Error message -> fail message in
  let upload_file = Filename.concat directory "note.txt" in
  Out_channel.with_open_bin upload_file (fun channel -> Out_channel.output_string channel "hello");
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    scripts := (sent.step, script) :: !scripts;
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "page.capture" ->
      let path = text (field "path" sent.args) in
      Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel png);
      answered (obj ["label",str "p1";"path",str path;"before",state ~url:"u" ~width:1;"after",state ~url:"u" ~width:1])
    | "space.finish" -> answered (obj ["spaceId",`Int 51;"closedSpace",`Bool true;
        "keptManagedLabels",`List [];"closedManagedLabels",`List [];"preservedUnmanagedCount",`Int 0])
    | "page.target" -> answered resolved
    | "page.pointer" | "page.keyboard" | "page.touch" -> input_answer ()
    | "page.input" -> dom_answer (obj ["action",str "fill"])
    | "page.open" -> answered (obj ["label",str "p4";"error",`Null;"tab",obj ["url",str "https://example.test/";"title",str "New";"active",`Bool true];"downloads",`List []])
    | "page.goto" -> answered (obj ["error",`Null;"tab",obj ["url",str "https://example.test/";"title",str "Next"];"downloads",`List []])
    | "page.stop_loading" -> answered (obj ["spaceId",`Int 51;"label",str "p1";"targetId",str "T1";
        "openedBy",str "agent";"method",str "Page.stopLoading";"returned",`Bool true])
    | "page.close" -> answered (obj ["closed",`Bool true])
    | "page.reload" | "page.history" -> answered (obj ["error",`Null;"tab",obj ["url",str "https://example.test/";"title",str "Back"];"downloads",`List []])
    | "page.snapshot" -> answered (obj ["label",str "p1";"url",str "u";"title",str "T";"snapshot",str "root";"truncated",`Bool false;"chars",`Int 4;"documentLoading",`Bool false])
    | "page.dialog" -> answered (obj ["answered",`Bool true;"dialog",ego_dialog ~default:"def" "prompt" "name?"])
    | "page.target_input" -> answered (obj ["urlBefore",str observed_url;"receipt",obj [];"error",`Null;
        "tab",obj ["url",str observed_url;"title",str "Slack"]])
    | "page.downloads" -> answered (obj ["since",`Null;"rows",`List []])
    | "page.cookies" -> answered (storage_answer ())
    | "page.network" -> answered (network_answer ())
    | "page.console" -> answered (console_answer ())
    | "page.set_cookie" -> answered (obj ["name",str "n";"domain",str "app.example.com";"path",str "/";"secure",`Bool false;
        "httpOnly",`Bool false;"session",`Bool true;"replaced",`Bool false])
    | "page.delete_cookie" -> answered (obj ["deleted",`List []])
    | "page.upload" -> answered (obj ["error",`Null;"dialog",`Null;"tab",`Null])
    | "page.choose_files" -> answered (obj ["error",`Null;"dialog",`Null;"tab",`Null])
    | "page.emulation" -> answered (obj ["applied",`List [];"before",`Null;"observed",`Null])
    | _ -> page_answer ~label:"p1" (obj ["url",str "u"]) in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:directory with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  List.iter (fun (verb, args) -> ignore (dispatch peer verb args))
    [ Live.Page_read, obj ["tabId",`Int 1];
      Live.Page_read, obj ["tabId",`Int 1;"includeHtml",`Bool true];
      Live.Page_elements, obj ["tabId",`Int 1;"within",str "#main"];
      Live.Page_scene, obj ["tabId",`Int 1];
      Live.Page_snapshot, obj ["tabId",`Int 1;"maxChars",`Int 1000;"scope",str "subtree";"root",str "@12"];
      Live.Page_downloads, obj ["tabId",`Int 1];
      Live.Page_cookies, obj ["tabId",`Int 1];
      Live.Page_network, obj ["tabId",`Int 1];
      Live.Page_console, obj ["tabId",`Int 1];
      Live.Page_capture, obj ["tabId",`Int 1];
      Live.Page_act, act_args (Lane.Action.Open_tab {url="https://example.test/";reach=Lane.Action.Anywhere});
      Live.Page_goto, obj ["tabId",`Int 1;"url",str "https://example.test/"];
      Live.Page_interact, interact_args (Lane.Click_node {document_id="d1";node_id="send"});
      Live.Page_interact, interact_args (Lane.Hover_at {point={x=0.5;y=0.5};viewport});
      Live.Page_interact, interact_args (Lane.Scroll_at {point={x=0.5;y=0.5};viewport;x=0;y=120});
      Live.Page_interact, interact_args (Lane.Press_key {document_id="d1";key=enter});
      Live.Page_interact, interact_args (Lane.Fill_node {target={document_id="d1";node_id="message"};text="hi"});
      Live.Page_interact, interact_args (Lane.Fill_target {target=Lane.Target_ref 5;text="hi"});
      Live.Page_interact, interact_args (Lane.Set_viewport (Lane.Fit {width=800;height=600}));
      Live.Page_interact, interact_args (Lane.Tap_at {point={x=0.5;y=0.5};viewport});
      Live.Page_interact, interact_args (Lane.Swipe {from={x=0.25;y=0.5};to_={x=0.75;y=0.5};viewport;via=[{x=0.5;y=0.25}];duration_ms=32});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=2;interaction=Lane.Action.Close_tab});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Reload});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Stop_loading});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Back});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Accept_dialog (Some "hi")});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Dismiss_dialog});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target=Lane.Action.File_input "#file";paths=[upload_file]}});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target=Lane.Action.Chooser_opener "#attach";paths=[upload_file]}});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Set_emulation {geolocation=Some {latitude=1.;longitude=2.;accuracy_m=10.};locale=Some "fr-FR";timezone=Some "UTC"}});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Clear_emulation});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Block_requests ["ads.example.com"]});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Unblock_requests});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Set_cookie {name="n";value="v";path="/";secure=false;http_only=false;same_site=None;max_age_sec=None}});
      Live.Page_act, act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Delete_cookie "n"}) ];
  check (result unit string) "finish" (Ok ()) (Peer.finish peer);
  check (list string) "every step"
    ["space.open";"tabs.list";"page.read";"page.document";"page.elements";"page.scene";"page.snapshot";"page.downloads";"page.cookies";"page.network";"page.console";"page.capture";
     "page.open";"page.goto";"page.target";"page.pointer";"page.pointer";"page.pointer";"page.keyboard";"page.input";"page.target_input";"page.viewport";"page.touch";"page.touch";
     "page.close";"page.reload";"page.stop_loading";"page.history";"page.dialog";"page.dialog";"page.upload";"page.choose_files";"page.emulation";"page.emulation";"page.block_requests";"page.block_requests";
     "page.set_cookie";"page.delete_cookie";"space.finish"]
    (List.rev_map fst !scripts);
  List.iter (fun (step, script) ->
    let file = Filename.concat directory (step ^ ".mjs") in
    Out_channel.with_open_bin file (fun channel -> Out_channel.output_string channel script);
    let pid = Unix.create_process "node" [|"node";"--check";file|] Unix.stdin Unix.stdout Unix.stderr in
    match Unix.waitpid [] pid with
    | _, Unix.WEXITED 0 -> ()
    | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> failf "the %s script does not parse as a module" step)
    !scripts;
  List.iter (fun (step, script) -> match step with
    | "page.touch" ->
      check bool "touch is CDP touch events" true (contains script "Input.dispatchTouchEvent");
      check bool "a failed touch is cancelled" true (contains script "touchCancel");
      check bool "with no touch emulation" false (contains script "setTouchEmulationEnabled")
    | "tabs.list" ->
      check bool "the tab list asks the browser for each tab's window" true (contains script "Browser.getWindowForTarget")
    | "page.block_requests" ->
      check bool "a block is a URLPattern on the Page's CDP session" true
        (contains script "Network.setBlockedURLs" && contains script "urlPatterns" && contains script ":*/*");
      check bool "with no glob that also matches a URL carrying the host in its query" false (contains script "urls:")
    | "page.cookies" ->
      check bool "the cookies are listed for the URL the page answered" true
        (contains script "Network.getCookies" && contains script "{urls: [seen.url]}");
      check bool "and the value is dropped in the SDK process" false (contains script "cookie.value")
    | "page.network" ->
      check bool "the log is read through the shared drain" true
        (contains script "mascNetworkLog(page)" && contains script Masc.Browser_ego_page_events.script)
    | "page.set_cookie" | "page.delete_cookie" ->
      check bool "a cookie is written and read back through the Page's CDP session" true
        (contains script "Network.setCookie" && contains script "Network.deleteCookies" && contains script "Network.getCookies");
      check bool "a delete names each cookie by its domain and path" true
        (contains script "{name: cookie.name, domain: cookie.domain, path: cookie.path}");
      check bool "and no value leaves the SDK process" false (contains script "held.value" || contains script "cookie.value")
    | "page.console" ->
      check bool "the console is read through the shared drain" true
        (contains script "mascConsoleRead(page, reason)" && contains script Masc.Browser_ego_page_events.script
         && contains script "egoAutomated.enable")
    | _ -> ())
    !scripts

(* The peer answers one verb of each kind the live lane carries. *)
let test_the_peer_serves_every_kind_of_work () =
  let directory = capture_directory () in
  let upload_file = Filename.concat directory "note.txt" in
  Out_channel.with_open_bin upload_file (fun channel -> Out_channel.output_string channel "hello");
  let peer = opened ~capture_directory:directory (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.capture" ->
      let path = text (field "path" sent.args) in
      Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel png);
      answered (obj ["label",str "p1";"path",str path;
        "before",(state ~url:"https://app.slack.com/" ~width:800);
        "after",(state ~url:"https://app.slack.com/" ~width:800)])
    | "page.read" | "page.document" | "page.elements" | "page.scene" -> page_answer ~label:"p1" (obj ["url",str "https://app.slack.com/"])
    | "page.native_workflow" -> answered (obj ["completed",`List [];"effectStarted",`Bool false;
        "completedEffect",`Bool false;"inputReleased",`Bool true;"failure",`Null;"urlBefore",str "https://app.slack.com/";"url",str "https://app.slack.com/";"title",str "Slack";
        "snapshot",str "root";"truncated",`Bool false;"chars",`Int 4])
    | "page.snapshot" -> answered (obj ["label",str "p1";"url",str "https://app.slack.com/";"title",str "Slack";
        "snapshot",str "root";"truncated",`Bool false;"chars",`Int 4;"documentLoading",`Bool false])
    | "page.target_input" -> answered (obj ["urlBefore",str "https://app.slack.com/";"receipt",obj [];"error",`Null;
        "tab",obj ["url",str "https://app.slack.com/";"title",str "Slack"]])
    | "page.activate" -> answered (obj ["spaceId",`Int 51;"label",str "p1";"targetId",str "T1";
        "urlBefore",str "https://app.slack.com/";"url",str "https://app.slack.com/";"title",str "Slack";
        "active",`Bool true;"window",obj ["windowId",`Int 7;"stateBefore",str "normal";"stateAfter",str "normal";"restored",`Bool false]])
    | "page.context" -> answered (obj ["dialog",`Null])
    | "page.open" -> answered (obj ["label",str "p4";"error",`Null;"tab",obj ["url",str "https://example.test/new";"title",str "New";"active",`Bool true];"downloads",`List []])
    | "page.goto" | "page.history" -> answered (obj ["error",`Null;"tab",obj ["url",str "https://example.test/next";"title",str "Next"];"downloads",`List []])
    | "page.stop_loading" -> answered (obj ["spaceId",`Int 51;"label",str "p1";"targetId",str "T1";
        "openedBy",str "agent";"method",str "Page.stopLoading";"returned",`Bool true])
    | "page.close" -> answered (obj ["closed",`Bool true])
    | "page.dialog" -> answered (obj ["answered",`Bool true;"dialog",ego_dialog "alert" "hello"])
    | "space.hand_off" -> answered (obj ["spaceId",`Int 51;"spaceName",str "masc"])
    | "space.adopt_tab" -> answered (obj ["label",str "p3";"targetId",str "T9";"openedBy",str "unknown"])
    | "page.downloads" -> answered (obj ["since",`Null;"rows",`List []])
    | "page.cookies" -> answered (storage_answer ())
    | "page.network" -> answered (network_answer ())
    | "page.console" -> answered (console_answer ())
    | "page.upload" -> answered (obj ["error",`Null;"dialog",`Null;"tab",`Null])
    | "page.emulation" -> answered (obj ["applied",`List [str "locale"];"before",`Null;"observed",`Null])
    | "page.block_requests" -> answered (obj ["blocked",`List [str "ads.example.com"]])
    | "page.set_cookie" -> answered (cookie_answer ~name:"n" ())
    | "page.delete_cookie" -> answered (obj ["deleted",`List []])
    | "page.target" -> answered resolved
    | "page.pointer" | "page.keyboard" | "page.viewport" | "page.touch" -> input_answer ()
    | "page.input" -> dom_answer (obj ["action",str "fill"])
    | other -> failf "unexpected step %s" other) in
  let mail = tab_number peer "T9" in
  let viewport : Lane.Pointer.viewport = {document_id="observed"; width=800.; height=600.; scroll_x=0.; scroll_y=0.} in
  let point : Lane.Pointer.point = {x=0.5;y=0.5} in
  let interact action = Lane.Page_interact {tab_id=1; expected_url=Some "https://app.slack.com/"; action} in
  let native_workflow = match Lane.Native_workflow.of_json (`Assoc ["tabId",`Int 1;"expectedUrl",`String "https://app.slack.com/";
      "steps",`List [];"maxChars",`Int 1000]) with
    | Ok request -> Lane.Page_native_workflow request | Error detail -> fail detail in
  let enter = match Lane.Keyboard.of_wire ~key:"Enter" ~modifiers:[] with Ok key -> key | Error message -> fail message in
  let live_verbs : Lane.verb list = Lane.[
    Tabs_list;
    Page_read {tab_id=Some 1; max_chars=None;links=false};
    Page_document {tab_id=1};
    Page_elements {tab_id=Some 1;filter={within=None;selector=None}};
    Page_capture {tab_id=1;options=None};
    Page_scene {tab_id=1; max_chars=1000; view=Content; scope=None};
    Page_snapshot {tab_id=1; max_chars=1000; scope=Snapshot_viewport};
    interact (Click_target (Target_ref 12));
    native_workflow;
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Stop_loading});
    interact (Click "#button");
    interact (Click_at {point;viewport;button=Pointer.Primary});
    interact (Scroll_at {point;viewport;x=0;y=120});
    interact (Hover_at {point;viewport});
    interact (Drag_to {source="#source";destination="#destination"});
    interact (Double_click_at {point;viewport});
    interact (Click_at {point;viewport;button=Pointer.Secondary});
    interact (Swipe {from=point;to_={x=0.75;y=0.5};viewport;via=[];duration_ms=0});
    interact (Press_key {document_id=viewport.document_id;key=enter});
    interact (Set_viewport (Fit {width=800;height=600}));
    interact Activate_tab;
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Back});
    Page_goto {url="https://example.test/next";tab_id=Some 1};
    Page_act (Action.On_tab {tab_id=2;interaction=Action.Close_tab});
    Page_act (Action.Open_tab {url="https://example.test/new";reach=Action.Anywhere});
    Page_context {tab_id=1};
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Dismiss_dialog});
    Page_act (Action.Control Action.Hand_off);
    Page_act (Action.Control (Action.Adopt_tab {tab_id=mail;expected_url="https://mail.example/"}));
    Page_downloads {tab_id=1};
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Upload {target=Action.File_input "#file";paths=[upload_file]}});
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Set_emulation {geolocation=None;locale=Some "fr-FR";timezone=None}});
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Block_requests ["ads.example.com"]});
    Page_cookies {tab_id=1};
    Page_network {tab_id=1};
    Page_console {tab_id=1};
    Page_act (Action.On_tab {tab_id=1;interaction=Action.Delete_cookie "n"}) ] in
  List.iter (fun asked ->
    let wire = Lane.verb_json asked in
    let name = Yojson.Safe.to_string wire in
    let verb = match Live.verb_of_wire Yojson.Safe.Util.(wire |> member "verb" |> to_string) with
      | Some verb -> verb
      | None -> failf "the lane put a verb on the wire that the peer does not decode: %s" name in
    match dispatch peer verb (Yojson.Safe.Util.member "args" wire) with
    | Ok _ -> ()
    | Error (Live.Before_effect detail | Live.Outcome_unknown detail | Live.Observed_failure {message=detail;_} | Live.Partial_failure {message=detail;_}) ->
      failf "the peer did not serve %s (%s)" name detail)
    live_verbs

(* The history scripts run in node against a stand-in for ego: one agent page
   whose history holds a.test then b.test. A move to an entry lands a little
   after the CDP call returns, as a navigation commits later; with [detaches]
   the first history read after it fails, as ego's did while the page changed
   renderer. With [same_url] both entries have one URL, as a pushState to the
   same address makes; [load] is what the load wait does after it notes the
   call. The stand-in prints the CDP calls and waits the script made. *)
let stand_in ~current ~navigation ~detaches ~same_url ~load ~stops_in_ms = Printf.sprintf {js|
const runStopsAt = Date.now() + %d;
const entries = [{id: 11, url: "https://a.test/", title: "A"}, {id: 12, url: "%s", title: "B"}];
let current = %d;
let detached = false;
const seen = [];
const loads = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen) + "\nloads " + JSON.stringify(loads)));
const page = {
  cdp: async (method, params) => {
    seen.push(method);
    if (method === "Page.getNavigationHistory" && detached) { detached = false; seen.push("detached"); throw new Error("Not attached to an active page"); }
    if (method === "Page.getNavigationHistory") return {currentIndex: current, entries};
    if (method !== "Page.navigateToHistoryEntry") throw new Error("unexpected " + method);
    %s
    const index = entries.findIndex(entry => entry.id === params.entryId);
    setTimeout(() => { current = index; }, 20);
    detached = %b;
    return {};
  },
  reload: async () => { seen.push("reload"); },
  info: async () => ({url: entries[current].url, title: entries[current].title, w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
  waitForTimeout: ms => new Promise(resolve => setTimeout(resolve, ms)),
  waitForLoadState: async (state, options) => { seen.push("load at " + current); loads.push({state: state ?? null, options: options ?? null}); %s },
};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", targetId: "T1", openedBy: "agent", url: entries[current].url, title: entries[current].title}],
  page: () => page,
});
|js} stops_in_ms (if same_url then "https://a.test/" else "https://b.test/") current navigation detaches load

let test_history_moves_one_entry () =
  let current = ref 1 and navigation = ref "" and detaches = ref false and same_url = ref false and load = ref ""
  and stops_in_ms = ref 10_000 in
  let output = ref "" and steps = ref [] in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [
        tab_row ~label:(str "p1") ~target:"T1" ~title:"B" ~url:"https://b.test/" ~active:true ();
        tab_row ~label:`Null ~target:"T9" ~title:"Mail" ~url:"https://mail.example/" ~active:false ()])
    | "page.history" | "page.reload" ->
      steps := sent :: !steps;
      output := in_node (stand_in ~current:!current ~navigation:!navigation ~detaches:!detaches
        ~same_url:!same_url ~load:!load ~stops_in_ms:!stops_in_ms ^ script);
      Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let on_tab ?(tab_id=1) interaction = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id;interaction})) in
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
    | None -> fail "the stand-in did not say what it saw" in
  (match on_tab Lane.Action.Back with
   | Ok receipt -> check string "back" {|{"inputReadiness":"command_settled","tabId":1,"action":"back","url":"https://a.test/","title":"A"}|} (Yojson.Safe.to_string receipt)
   | other -> failf "back was %s" (failure_kind other));
  check bool "it moved to the entry" true (List.mem "Page.navigateToHistoryEntry" (seen ()));
  check string "and waited for the load once the tab was on it" "load at 0" (List.hd (List.rev (seen ())));
  check bool "back runs within the action window" true ((List.hd !steps).window_s
    < Lane.reply_timeout_sec (Lane.Page_act (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Back})));
  let load_timeout () = match List.find_opt (String.starts_with ~prefix:"loads ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(Yojson.Safe.from_string (after ~prefix:"loads " line)
        |> to_list |> List.hd |> member "options" |> member "timeout" |> to_int)
    | None -> fail "the stand-in did not say how it waited for the load" in
  let margin = Yojson.Safe.Util.(member "answerMarginMs" (List.hd !steps).args |> to_int) in
  let timeout = load_timeout () in
  check bool "the load wait ends an answer margin before the run is stopped" true
    (timeout >= 1 && timeout <= !stops_in_ms - margin);
  stops_in_ms := margin + 200;
  navigation := "return {};";
  (match on_tab Lane.Action.Back with
   | Error (Live.Partial_failure {tab_id; receipt; _}) ->
     check int "a move that never lands answers for its tab" 1 tab_id;
     check string "before its run is stopped, with where the tab still is"
       {|{"inputReadiness":"command_settled","tabId":1,"action":"back","url":"https://b.test/","title":"B"}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "a move that never landed was %s" (failure_kind other));
  navigation := "";
  stops_in_ms := 10_000;
  current := 0;
  check string "no earlier page" "tab 1 has no earlier page in its history"
    (before_effect "back from the first entry" (on_tab Lane.Action.Back));
  check (list string) "and nothing moved" ["Page.getNavigationHistory"] (seen ());
  (match on_tab Lane.Action.Forward with
   | Ok receipt -> check string "forward" {|{"inputReadiness":"command_settled","tabId":1,"action":"forward","url":"https://b.test/","title":"B"}|} (Yojson.Safe.to_string receipt)
   | other -> failf "forward was %s" (failure_kind other));
  current := 1;
  check string "no later page" "tab 1 has no later page in its history"
    (before_effect "forward from the last entry" (on_tab Lane.Action.Forward));
  (match on_tab Lane.Action.Reload with
   | Ok receipt -> check string "reload" {|{"inputReadiness":"command_settled","tabId":1,"action":"reload","url":"https://b.test/","title":"B"}|} (Yojson.Safe.to_string receipt)
   | other -> failf "reload was %s" (failure_kind other));
  check (list string) "a reload is ego's own" ["reload"] (seen ());
  detaches := true;
  (match on_tab Lane.Action.Back with
   | Ok receipt -> check string "back past a failed read" {|{"inputReadiness":"command_settled","tabId":1,"action":"back","url":"https://a.test/","title":"A"}|} (Yojson.Safe.to_string receipt)
   | other -> failf "a move with a failed read while waiting was %s" (failure_kind other));
  check bool "a read failed while it waited" true (List.mem "detached" (seen ()));
  detaches := false;
  same_url := true;
  (match on_tab Lane.Action.Back with
   | Ok receipt -> check string "back to an entry with the same URL" {|{"inputReadiness":"command_settled","tabId":1,"action":"back","url":"https://a.test/","title":"A"}|} (Yojson.Safe.to_string receipt)
   | other -> failf "a move to the same URL was %s" (failure_kind other));
  check string "it waited for the entry, not the URL" "load at 0" (List.hd (List.rev (seen ())));
  same_url := false;
  load := {|throw new Error("Timeout 30000ms exceeded");|};
  (match on_tab Lane.Action.Back with
   | Error (Live.Partial_failure {receipt; message; _}) ->
     check string "a load wait that failed answers where the tab is" {|{"inputReadiness":"command_settled","tabId":1,"action":"back","url":"https://a.test/","title":"A"}|} (Yojson.Safe.to_string receipt);
     check string "and what failed" "Timeout 30000ms exceeded" message
   | other -> failf "a failed load wait was %s" (failure_kind other));
  load := "";
  navigation := {|throw new Error("net::ERR_ABORTED");|};
  (match on_tab Lane.Action.Back with
   | Error (Live.Partial_failure {tab_id; receipt; message}) ->
     check int "the tab" 1 tab_id;
     check string "where it is now" {|{"inputReadiness":"command_settled","tabId":1,"action":"back","url":"https://b.test/","title":"B"}|} (Yojson.Safe.to_string receipt);
     check string "what failed" "net::ERR_ABORTED" message
   | other -> failf "a failed move was %s" (failure_kind other));
  let mail = tab_number peer "T9" in
  let before = List.length !steps in
  check bool "the operator's tab" true
    (contains (before_effect "the operator's tab" (on_tab ~tab_id:mail Lane.Action.Back)) "is unmanaged");
  check int "ran no script" before (List.length !steps)

(* ego times its own page.goto and page.reload, and the server sets no
   deadline on these steps. The stand-in prints the options each call got. *)
let navigation_stand_in = {js|
const seen = [];
let opened = false;
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
const methods = {
  goto: async (url, options) => { seen.push({call: "goto", options: options ?? null}); },
  reload: async options => { seen.push({call: "reload", options: options ?? null}); },
  info: async () => ({url: "https://a.test/", title: "A", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
};
const page = {label: "p1", ...methods};
const fresh = {label: "p2", ...methods};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", targetId: "T1", openedBy: "agent", url: "https://a.test/", title: "A", active: !opened},
    ...(opened ? [{label: "p2", targetId: "T2", openedBy: "agent", url: "https://a.test/", title: "A", active: true}] : [])],
  page: label => label === "p2" ? fresh : page,
  newPage: async () => { opened = true; return fresh; },
});
|js}

let test_sdk_timed_navigation_waits_the_reply_window () =
  let output = ref "" in
  let run ~window_s script = match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"A" ~url:"https://a.test/" ~active:true ()])
    | "page.open" | "page.goto" | "page.reload" -> output := in_node (navigation_stand_in ^ script); Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let seen verb args =
    (match dispatch peer verb args with
     | Ok _ -> ()
     | other -> failf "the step was %s" (failure_kind other));
    match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.to_string (Yojson.Safe.from_string (after ~prefix:"seen " line))
    | None -> fail "the stand-in did not say what it saw" in
  let waits call verb =
    Printf.sprintf {|[{"call":"%s","options":{"timeout":%d}}]|} call
      (Float.to_int (Lane.reply_timeout_sec verb *. 1000.)) in
  let reload = Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Reload} in
  check string "a reload waits the command's reply window"
    (waits "reload" (Lane.Page_act reload)) (seen Live.Page_act (act_args reload));
  check string "a move waits the command's reply window"
    (waits "goto" (Lane.Page_goto {url="https://b.test/";tab_id=Some 1}))
    (seen Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://b.test/"]));
  let open_tab = Lane.Action.Open_tab {url="https://c.test/";reach=Lane.Action.Anywhere} in
  check string "a new tab's first move waits the command's reply window"
    (waits "goto" (Lane.Page_act open_tab)) (seen Live.Page_act (act_args open_tab))

(* ego may throw for a new tab after it made it. Only a Space without a tab
   that was not there before is told as nothing done. *)
let test_a_new_tab_that_threw_is_told_by_the_tabs_there () =
  let space = ref "" in
  let peer = peer_in_node ~step:"page.open" ~space in
  let opening ~tabs ~new_page =
    space := Printf.sprintf {js|
const rows = [{targetId: "T1"}];
const taskSpace = async () => ({ownership: "agent", tabs: async () => { %s }, newPage: async () => { %s }});
|js} tabs new_page;
    dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://c.test/";reach=Lane.Action.Anywhere})) in
  check string "a refusal that made no tab keeps ego's words" "Page budget reached"
    (before_effect "a refused tab" (opening ~tabs:"return rows;" ~new_page:{|throw new Error("Page budget reached");|}));
  (match opening ~tabs:"return rows;" ~new_page:{|rows.push({targetId: "T2"}); throw new Error("Timeout exceeded");|} with
   | Error (Live.Outcome_unknown detail) ->
     check bool "a tab that was made is not denied" true
       (contains detail "Timeout exceeded" && contains detail "list this connection's tabs before opening another")
   | other -> failf "a tab made before the throw was %s" (failure_kind other));
  check string "tabs that were not read prove nothing" "unknown"
    (failure_kind (opening ~tabs:{|throw new Error("no listing");|} ~new_page:{|throw new Error("Page budget reached");|}))

(* A tab that is kept to some hosts is kept before it goes anywhere, and a
   browser that cannot do that makes no tab. *)
let test_a_tab_is_kept_to_its_hosts_before_it_goes_anywhere () =
  let space = ref "" in
  let peer = peer_in_node ~step:"page.open" ~space in
  let opening own_keys =
    space := {js|
const did = [], rows = [{targetId: "T1"}];
globalThis.ego = {|js} ^ own_keys ^ {js|};
const taskSpace = async () => ({ownership: "agent", tabs: async () => rows, newPage: async () => {
  rows.push({label: "p2", targetId: "T2", url: "chrome-error://chromewebdata/", title: "", active: true});
  return {label: "p2", targetId: "T2", waitForEvent: () => new Promise(() => {}),
    goto: async () => { did.push("goto"); throw new Error("net::ERR_BLOCKED_BY_CLIENT"); }};
}});
|js};
    dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab
      {url="https://a.test/";reach=Lane.Action.Only_hosts ["a.test";"b.test"]})) in
  (match opening {js|
  [Symbol.for("masc-browser.keep-to-hosts")]: async (target, hosts) => { did.push("keep " + target + " to " + hosts.join()); },
  [Symbol.for("masc-browser.left-for")]: async () => did.join(", ") === "keep T2 to a.test,b.test, goto" ? "login.test" : null
|js} with
   | Ok receipt -> check string "where it wanted to go" "login.test" (text (field "leftFor" receipt))
   | other -> failf "a tab that was kept to its hosts was %s" (failure_kind other));
  check bool "a browser without it makes no tab" true
    (contains (before_effect "a tab that cannot be kept" (opening "")) "cannot keep a page to some hosts")

let test_native_workflow_json_headers () =
  let shim = {js|
const page = {
  url: async () => 'https://app.slack.com/', title: async () => 'Fixture',
  info: async () => ({dialog:null}), snapshot: async () => 'root', evaluate: async () => false,
  waitForEvent: () => new Promise(() => {}),
  fetch: async (url, options) => ({own:Object.hasOwn(options.headers,'__proto__'),
    value:options.headers.__proto__,plain:Object.getPrototypeOf(options.headers)===Object.prototype})
};
const taskSpace = async () => ({ownership:'agent',
  tabs:async () => [{label:'p1',openedBy:'agent'}],page:() => page});
|js} in
  let run ~window_s script = match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "page.native_workflow" -> Ok (in_node (shim ^ script))
    | other -> failf "unexpected envelope fixture step %s" other in
  let peer=match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.)
      ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:(capture_directory ()) with
    | Ok value -> value | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let args=obj ["tabId",`Int 1;"expectedUrl",str "https://app.slack.com/";"maxChars",`Int 100;
    "steps",`List [obj ["method",str "fetch";"url",str "/api";
      "options",obj ["headers",obj ["__proto__",str "keep-me"]]]]] in
  match dispatch peer Live.Page_native_workflow args with
  | Error _ -> fail "the actual production envelope lost valid fetch data"
  | Ok reply ->
    let receipt=field "receipt" (List.hd (Yojson.Safe.Util.to_list (field "completed" reply))) in
    check bool "special header remains an own data property" true (field "own" receipt = `Bool true);
    check string "header bytes are preserved" "keep-me" (text (field "value" receipt));
    check bool "data never changes the headers prototype" true (field "plain" receipt = `Bool true)

let suites =
  [ ( "navigation and scripts"
    , [ test_case "production workflow envelope preserves special JSON header keys" `Quick test_native_workflow_json_headers
      ; test_case "the scripts parse as modules" `Quick test_the_scripts_parse_as_modules
      ; test_case "history moves one entry and waits for it" `Quick test_history_moves_one_entry
      ; test_case "SDK-timed navigation waits the command's reply window" `Quick test_sdk_timed_navigation_waits_the_reply_window
      ; test_case "a new tab that threw is told by the tabs there" `Quick test_a_new_tab_that_threw_is_told_by_the_tabs_there
      ; test_case "a tab is kept to its hosts before it goes anywhere" `Quick test_a_tab_is_kept_to_its_hosts_before_it_goes_anywhere
      ; test_case "the peer serves every kind of work" `Quick test_the_peer_serves_every_kind_of_work
      ] )
  ]
