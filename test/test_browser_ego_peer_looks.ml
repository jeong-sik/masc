open Alcotest
open Test_browser_ego_peer_fixture

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Util = Yojson.Safe.Util

(* The production step script runs in node over the small page of
   browser_ego_page_stand_in.js. [page] is what a case puts on that page. *)
let page_stand_in = lazy (In_channel.with_open_bin "browser_ego_page_stand_in.js" In_channel.input_all)

(* What came back of a run: the receipt, whether it went to its end, and what
   the page was asked and where it was pressed. *)
type run = { receipt : Yojson.Safe.t; finished : bool; seen : Yojson.Safe.t }

let run_on ~page steps =
  let directory = capture_directory () and output = ref "" in
  let run ~window_s script = match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | "page.native_workflow" ->
      output := in_node (String.concat "\n" [Lazy.force page_stand_in; page; script]);
      Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:directory with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let result = dispatch peer Live.Page_native_workflow
      (obj ["tabId",`Int 1;"expectedUrl",str observed_url;"maxChars",`Int 1000;"steps",`List steps]) in
  check (list string) "no picture file is left" [] (Array.to_list (Sys.readdir directory));
  let seen = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.from_string (after ~prefix:"seen " line)
    | None -> fail "the stand-in did not say what it saw" in
  check (list string) "the page listens to nothing for the run any more" []
    (List.map text (Util.to_list (field "listening" seen)));
  match result with
  | Ok receipt -> {receipt;finished=true;seen}
  | Error (Live.Observed_failure {receipt;_}|Live.Partial_failure {receipt;_}) -> {receipt;finished=false;seen}
  | Error (Live.Before_effect detail|Live.Outcome_unknown detail) -> failf "the run kept no receipt: %s" detail

let step method_ fields = obj (("method",str method_)::fields)
let click fields = step "mouse.click" (["x",`Int 15;"y",`Int 15] @ fields)
let click_on selector = step "click" ["selector",str selector]
let until_quiet = step "waitForQuiet" []
let quiet milliseconds = step "waitForQuiet" ["milliseconds",`Int milliseconds]
let look fields = step "screenshot" fields

let row run index = List.nth (Util.to_list (field "completed" run.receipt)) index
let receipt run index = field "receipt" (row run index)
let landed run index = field "landed" (row run index)
let picture run index = List.nth (Util.to_list (field "pictures" run.receipt)) index
let presses run = List.length (Util.to_list (field "pressed" run.seen))

(* The stand-in's picture is a PNG signature, then what was on the page. *)
let pictured run index =
  let bytes = Base64.decode_exn (text (field "data" (picture run index))) in
  Yojson.Safe.from_string (after ~prefix:"\137PNG\r\n\026\n" bytes)

let same_json label expected actual = check string label (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)

(* The button asks the server, and the answer comes 900 ms later. The page also
   has a spinner that never ends, a request whose answer it keeps open, a frame
   from another site, whose document ends where the page is not told, and a
   worker, whose script does so as well. *)
let panel_page = {js|
const body = new Element('body', {box: [0, 0, 800, 600]}, [
  new Element('button', {box: [0, 0, 100, 40], text: 'Open', press() {
    send({url: 'https://app.slack.com/panel', answered: 900, then: () => append(body, new Element('p', {text: 'Loaded'}))});
  }}, [new Element('svg', {box: [10, 10, 20, 20]})])]);
show('https://app.slack.com/', body);
tab.document.animations = [{playState: 'running', effect: {target: body, getComputedTiming: () => ({endTime: Infinity})}}];
send({url: 'https://app.slack.com/stream', answered: 0, ends: false});
send({url: 'https://pay.example.org/', type: 'Document', frame: 'F1', answered: 0, ends: false});
send({url: 'blob:https://app.slack.com/1', type: 'Script', loader: ''});
|js}

let test_one_run_presses_waits_and_looks () =
  let corner = obj ["x",`Float 700.;"y",`Float 500.;"width",`Float 100.;"height",`Float 100.] in
  let run = run_on ~page:panel_page [ click []; until_quiet; look [];
      look ["region",obj ["x",`Int 700;"y",`Int 500;"width",`Int 400;"height",`Int 400];"zoom",`Int 4] ] in
  check bool "every step ran" true run.finished;
  same_json "the button took the press on its icon"
    (obj ["outcome",str "clicked";"element",str {|button "Open"|};"x",`Int 15;"y",`Int 15]) (landed run 0);
  check bool "the page came to rest" true (Util.to_bool (field "quiet" (receipt run 1)));
  same_json "the picture is of the page after the answer"
    (obj ["clip",`Null;"text",str "Open Loaded"]) (pictured run 0);
  same_json "the first picture shows the whole viewport"
    (obj ["x",`Float 0.;"y",`Float 0.;"width",`Float 800.;"height",`Float 600.]) (field "region" (picture run 0));
  same_json "a region ends at the edge of the viewport" corner (field "region" (picture run 1));
  (* The page has two device pixels to a CSS pixel. *)
  same_json "a zoom is picture pixels per CSS pixel"
    (obj ["x",`Int 700;"y",`Int 500;"width",`Int 100;"height",`Int 100;"scale",`Int 2])
    (field "clip" (pictured run 1))

let viewport_of ?(document=1) ?(scroll_y=0.) () =
  let document_id = String.concat "" (List.init 16 (fun _ -> Printf.sprintf "%02x" document)) in
  "viewport",Browser_lane.Pointer.(viewport_to_json {viewport with document_id;scroll_y})

let test_a_press_is_bound_to_the_viewport_it_was_aimed_in () =
  let run = run_on ~page:panel_page [look []; click [viewport_of ()]] in
  check bool "the viewport of the picture is the one that a press takes" true run.finished;
  check int "pressed" 1 (presses run);
  same_json "a picture reports that viewport" (snd (viewport_of ())) (field "viewport" (picture run 0));
  let on_the_way = panel_page ^ "leave('https://app.slack.com/next', 20000, new Element('body'));" in
  List.iter (fun (name, page, seen) ->
    let run = run_on ~page [step "url" []; click [seen]; click []] in
    check bool (name ^ ": the run stops") false run.finished;
    check int (name ^ ": nothing is pressed") 0 (presses run);
    same_json (name ^ ": the steps before it keep their answers") (str observed_url) (receipt run 0))
    [ "a page that scrolled", panel_page, viewport_of ~scroll_y:300. ();
      "another document", panel_page, viewport_of ~document:2 ();
      "a page on its way to another document", on_the_way, viewport_of () ]

let test_a_wait_that_runs_out_names_what_moves () =
  List.iter (fun (name, page, moving) ->
    let run = run_on ~page [quiet 2000; step "url" []] in
    check bool (name ^ ": the steps after the wait still run") true run.finished;
    let wait = receipt run 0 in
    check bool (name ^ ": the page is not called still") false (Util.to_bool (field "quiet" wait));
    check bool (name ^ ": " ^ moving ^ " is named") true
      (List.exists (fun said -> contains (text said) moving) (Util.to_list (field "still" wait))))
    [ "a script that keeps writing", {js|
const log = new Element('div', {role: 'log', text: 'tick'});
show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}, [log]));
const beat = () => { change(log, node => { node.text += '.'; }); later(200, beat); };
beat();
|js}, {|log "tick|};
      "an animation that has an end", {js|
const dialog = new Element('dialog', {'aria-label': 'Invite'});
show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}, [dialog]));
tab.document.animations = [{playState: 'running', effect: {target: dialog, getComputedTiming: () => ({endTime: 9000})}}];
|js}, {|dialog "Invite"|};
      "a request without an answer", {js|
show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}));
send({url: 'https://app.slack.com/slow'});
|js}, "https://app.slack.com/slow" ]

(* A Keeper that gives it 300 ms means that so much stillness will do. *)
let test_a_short_wait_asks_for_as_much_stillness_as_it_has_time () =
  let is_quiet page = Util.to_bool (field "quiet" (receipt (run_on ~page [quiet 300]) 0)) in
  let log = {js|
const log = new Element('div', {role: 'log', text: 'tick'});
show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}, [log]));
|js} in
  check bool "a page at rest" true (is_quiet log);
  check bool "a page that changes every 200 ms" false
    (is_quiet (log ^ "const beat = () => { change(log, node => { node.text += '.'; }); later(200, beat); }; beat();"))

(* The old document leaves a request behind that nothing will ever end. *)
let link_page = {js|
show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}, [
  new Element('a', {box: [0, 0, 100, 40], href: '/next', text: 'Next', press() {
    send({url: 'https://app.slack.com/unread'});
    leave('https://app.slack.com/next', 20000, new Element('body', {box: [0, 0, 800, 600], text: 'Arrived'}));
  }})]));
|js}

let test_a_wait_follows_the_page_to_its_next_document () =
  let run = run_on ~page:link_page [click []; quiet 5000; quiet 60000; look []] in
  check bool "every step ran" true run.finished;
  same_json "the link took the press and the page left"
    (obj ["outcome",str "left";"element",str {|a "Next"|};"x",`Int 15;"y",`Int 15]) (landed run 0);
  check bool "the first wait ran out on the way" false (Util.to_bool (field "quiet" (receipt run 1)));
  check bool "the second saw the next document at rest" true (Util.to_bool (field "quiet" (receipt run 2)));
  check string "the picture is of the next document" "Arrived" (text (field "text" (pictured run 0)));
  check int "a question would have stopped the document that was on its way" 0
    (to_int (field "askedOnTheWay" run.seen))

(* The selector finds an icon that is in another button than the one meant. *)
let test_a_click_is_on_the_picture_that_shows_what_it_pressed () =
  let run = run_on ~page:{js|
show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}, [
  new Element('button', {box: [20, 40, 100, 40], text: 'Cancel'}, [new Element('svg', {id: 'save', box: [30, 50, 20, 20]})])]));
|js} [ click_on "#save"; look []; click_on "#save";
      look ["region",obj ["x",`Int 400;"y",`Int 300;"width",`Int 100;"height",`Int 100]]; click_on "#save";
      step "evaluate" ["source",str "window.scrollY = 300"]; click_on "#save"; look [] ] in
  check bool "every step ran" true run.finished;
  same_json "a selector's click names the control that took it, and where"
    (obj ["outcome",str "clicked";"element",str {|button "Cancel"|};"x",`Int 40;"y",`Int 60]) (landed run 0);
  let marked name run pictures = List.iteri (fun index steps ->
    same_json name steps (field "clicks" (picture run index))) pictures in
  marked "the last picture before a click that shows its place has it, or the first one after it" run
    [`List [`Int 0;`Int 2;`Int 4]; `Null; `List [`Int 6]];
  marked "a click that left the page is on the picture of that page"
    (run_on ~page:link_page [look []; click []; quiet 60000; look []]) [`List [`Int 1]; `Null]

let test_a_click_says_what_took_it () =
  let with_element element = "show('https://app.slack.com/', new Element('body', {box: [0, 0, 800, 600]}, [" ^ element ^ "]));" in
  List.iter (fun (name, page, outcome, element) ->
    let run = run_on ~page [click []] in
    check bool (name ^ ": a click that the browser confirmed is done") true run.finished;
    check int (name ^ ": pressed once") 1 (presses run);
    let landed = landed run 0 in
    check string name outcome (text (field "outcome" landed));
    check (option string) (name ^ ": the element") element (Util.to_string_option (field "element" landed));
    check (pair (option int) (option int)) (name ^ ": where it was pressed")
      (if String.equal outcome "unknown" then (None,None) else (Some 15,Some 15))
      Util.(to_int_option (field "x" landed), to_int_option (field "y" landed)))
    [ "a control is named, not the words on it",
        with_element {js|new Element('a', {href: '/x', 'aria-label': 'Settings'}, [new Element('b', {box: [0, 0, 100, 40], text: 'S'})])|js},
        "clicked", Some {|a "Settings"|};
      "what a person typed is not part of a name",
        with_element {js|new Element('input', {box: [0, 0, 100, 40], text: 'my secret', placeholder: 'Password'})|js},
        "clicked", Some {|input "Password"|};
      "nor of the name of what is around an editor",
        with_element {js|new Element('section', {id: 'note', box: [0, 0, 100, 40]}, [new Element('div', {contenteditable: 'true', text: 'my draft'})])|js},
        "clicked", Some "section#note";
      "a button that went away while it was held",
        with_element {js|new Element('button', {box: [0, 0, 100, 40], text: 'Save', hold() { tab.body.children = []; }})|js},
        "pressed", Some {|button "Save"|};
      "a button in a frame of the same site",
        with_element {js|new Element('iframe', {id: 'pay', box: [10, 5, 300, 200]})|js}
        ^ "fillFrame(tab.body.children[0], new Element('body', {box: [0, 0, 298, 198]}, ["
        ^ "new Element('button', {box: [0, 0, 100, 40], text: 'Pay'})]));",
        "clicked", Some {|button "Pay"|};
      "a button, while a frame beside it goes to another origin",
        "const frame = new Element('iframe', {box: [200, 0, 300, 200]});"
        ^ with_element {js|new Element('button', {box: [0, 0, 100, 40], text: 'Save', hold() {
  frame.contentDocument.defaultView.removeEventListener = () => { throw new Error('this window is of another origin'); };
  frame.contentDocument = null;
}}), frame|js} ^ "fillFrame(frame, new Element('body'));",
        "clicked", Some {|button "Save"|};
      "a frame that keeps its events to itself",
        with_element {js|new Element('iframe', {box: [0, 0, 100, 40], title: 'Checkout'})|js},
        "unseen", Some {|iframe "Checkout"|};
      "a page that could not be asked",
        with_element "" ^ "leave('https://app.slack.com/next', 20000, new Element('body'));",
        "unknown", None ]

(* A top-level [let] or [class] of the page hides the window's own name. *)
let test_a_page_may_use_the_same_names () =
  let run = run_on ~page:(panel_page ^ {js|
vm.runInContext('let scrollX, scrollY, innerWidth, innerHeight, performance; class Node {}', tab.context);
|js}) [look ["zoom",`Int 1]; click []; quiet 5000] in
  check bool "every step ran" true run.finished;
  check string "the picture has its place and the click on it" "[1]"
    (Yojson.Safe.to_string (field "clicks" (picture run 0)));
  check string "the click has its evidence" "clicked" (text (field "outcome" (landed run 1)));
  check bool "the wait saw the page at rest" true (Util.to_bool (field "quiet" (receipt run 2)))

let test_a_picture_that_fell_short_does_not_stop_the_run () =
  let scrolled = run_on ~page:(panel_page ^ {js|
const shoot = page.screenshot;
page.screenshot = async options => { const path = await shoot(options); tab.window.scrollY = 40; return path; };
|js}) [look []; step "url" []] in
  check bool "the page scrolled under the picture" true scrolled.finished;
  check string "the picture is there" "Open" (text (field "text" (pictured scrolled 0)));
  check bool "it says that its pixels are no coordinates" true
    (field "region" (picture scrolled 0) = `Null && field "placeUnavailable" (picture scrolled 0) <> `Null);
  let unreadable = run_on ~page:(panel_page ^ {js|
page.screenshot = async ({path}) => { writeFileSync(path, 'not a picture'); return path; };
|js}) [look []; step "url" []] in
  check bool "ego wrote something else" true unreadable.finished;
  check bool "the entry says why there is no picture" true
    (field "data" (picture unreadable 0) = `Null && field "unavailable" (picture unreadable 0) <> `Null)

let suites =
  [ ( "looks"
    , [ test_case "one run presses, waits and looks" `Quick test_one_run_presses_waits_and_looks
      ; test_case "a press is bound to the viewport it was aimed in" `Quick test_a_press_is_bound_to_the_viewport_it_was_aimed_in
      ; test_case "a wait that runs out names what moves" `Quick test_a_wait_that_runs_out_names_what_moves
      ; test_case "a short wait asks for as much stillness as it has time" `Quick
          test_a_short_wait_asks_for_as_much_stillness_as_it_has_time
      ; test_case "a wait follows the page to its next document" `Quick test_a_wait_follows_the_page_to_its_next_document
      ; test_case "a click says what took it" `Quick test_a_click_says_what_took_it
      ; test_case "a page may use the same names for its own" `Quick test_a_page_may_use_the_same_names
      ; test_case "a click is on the picture that shows what it pressed" `Quick
          test_a_click_is_on_the_picture_that_shows_what_it_pressed
      ; test_case "a picture that fell short does not stop the run" `Quick test_a_picture_that_fell_short_does_not_stop_the_run
      ] )
  ]
