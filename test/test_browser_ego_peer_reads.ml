open Alcotest
open Test_browser_ego_peer_fixture

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Lane = Browser_lane

let test_reads_run_the_shared_page_scripts () =
  let asked = ref [] in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.read" -> page_answer ~label:"p1" (obj ["url",str "https://app.slack.com/";"title",str "Slack";
        "text",str "hello";"chars",`Int 5;"truncated",`Bool false])
    | "page.elements" -> page_answer ~label:"p1" (obj ["url",str "https://app.slack.com/";"title",str "Slack";
        "within",str "#main";"withinMatches",`Int 1;"total",`Int 0;"truncated",`Bool false;"elements",`List []])
    | "page.scene" -> page_answer ~label:"p2" (obj ["url",str "about:blank";"items",`List []])
    | "page.document" -> page_answer ~label:"p1" (obj ["documentId",str "d1";"url",str "https://app.slack.com/";
        "title",str "Slack";"html",str "<html></html>";"htmlComplete",`Bool true;"htmlUnavailableReason",`Null])
    | other -> failf "unexpected step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  (match dispatch peer Live.Page_read (obj ["tabId",`Int 1;"includeHtml",`Bool true]) with
   | Ok page -> check int "the document's tabId" 1 (Yojson.Safe.Util.to_int (field "tabId" page));
     check string "the document source" "<html></html>" (text (field "html" page))
   | Error _ -> fail "the document read failed");
  check bool "the document script is the shared one" true
    (String_util.contains_substring (text (field "fn" (List.hd !asked).args)) Lane.Document.runtime);
  (match dispatch peer Live.Page_read (obj ["tabId",`Int 1;"maxChars",`Int 10]) with
   | Ok page -> check int "tabId" 1 (Yojson.Safe.Util.to_int (field "tabId" page));
     check string "text" "hello" (text (field "text" page))
   | Error _ -> fail "the read failed");
  let read = List.hd !asked in
  check string "by label" "\"p1\"" (Yojson.Safe.to_string (field "label" read.args));
  check string "the cap reaches the page" "10" (text (field "input" read.args));
  check bool "the text script is the shared one" true
    (String_util.contains_substring (text (field "fn" read.args)) Masc.Browser_page_script.(shown text));
  ignore (dispatch peer Live.Page_read (obj ["tabId",`Int 1;"maxChars",`Int 10;"links",`Bool true]));
  check bool "a read with links runs its own script" true
    (String_util.contains_substring (text (field "fn" (List.hd !asked).args)) Masc.Browser_page_script.(shown linked_text));
  (match dispatch peer Live.Page_elements (obj ["tabId",`Int 1;"within",str "#main"]) with
   | Ok page -> check int "withinMatches" 1 (Yojson.Safe.Util.to_int (field "withinMatches" page))
   | Error _ -> fail "the element read failed");
  check string "within reaches the page" {|{"within":"#main","answerLimit":2097152}|} (text (field "input" (List.hd !asked).args));
  ignore (before_effect "an empty within" (dispatch peer Live.Page_elements (obj ["tabId",`Int 1;"within",str ""])));
  (match dispatch peer Live.Page_scene (obj ["tabId",`Int 2;"maxChars",`Int 100]) with
   | Ok page -> check int "the page of label p2" 2 (Yojson.Safe.Util.to_int (field "tabId" page))
   | Error _ -> fail "the scene read failed");
  check string "the scene reads" {|{"mode":"read","tabId":2,"maxChars":100}|} (text (field "input" (List.hd !asked).args));
  check bool "a scene says when the page is still arriving" true
    (String_util.contains_substring (text (field "fn" (List.hd !asked).args))
       Masc.Browser_page_script.(shown Masc.Browser_scene_script.read_call));
  (* No tabId reads the active tab, which the script finds. *)
  ignore (dispatch peer Live.Page_read (obj []));
  check string "the active tab" "null" (Yojson.Safe.to_string (field "label" (List.hd !asked).args))

let test_refusals_run_no_script () =
  let ran = ref [] in
  let peer = opened (fun sent ->
    ran := sent.step :: !ran;
    match sent.step with
    | "tabs.list" -> answered tabs
    | other -> failf "%s ran a script" other) in
  let mail = tab_number peer "T9" in
  ran := [];
  let operator = before_effect "the operator's tab" (dispatch peer Live.Page_read (obj ["tabId",`Int mail])) in
  check bool "reports unmanaged status without attributing origin" true (String_util.contains_substring operator "is unmanaged");
  check string "a number no label has and this connection did not count" "browser tab is no longer present"
    (before_effect "an unknown tab" (dispatch peer Live.Page_capture (obj ["tabId",`Int (mail + 1)])));
  ignore (before_effect "a cap past the limit" (dispatch peer Live.Page_read (obj ["tabId",`Int 1;"maxChars",`Int 100_001])));
  List.iter (fun verb -> ignore (before_effect (Live.verb_to_wire verb) (dispatch peer verb (obj ["tabId",`Int 1]))))
    [Live.Page_interact; Live.Page_act; Live.Page_goto];
  check (list string) "no script ran" [] !ran

let test_answers_outside_the_frame () =
  let reply = ref (Ok "") in
  let peer = opened (fun _ -> !reply) in
  let failure output =
    reply := output; before_effect "a broken answer" (dispatch peer Live.Tabs_list (obj [])) in
  check bool "no answer line" true
    (String_util.contains_substring (failure (Ok "Error: top_level_marker\n")) "ended without an answer");
  check bool "two answer lines" true
    (String_util.contains_substring
       (failure (Ok (Peer.result_marker ^ {|{"ok":true,"value":[]}|} ^ "\n" ^ Peer.result_marker ^ {|{"ok":true,"value":[]}|})))
       "more than once");
  check string "exit code" "ego-browser nodejs exited with code 1: ego's nodejs process exited with code 1."
    (failure (Error (Peer.Exited {code=1;output="ego's nodejs process exited with code 1.\n"})));
  check bool "timed out" true
    (String_util.contains_substring (failure (Error Peer.Timed_out)) "did not finish in time");
  check string "ego's refusal" "page p2 was closed" (failure (refused "page p2 was closed"));
  let long = String.concat "" (List.init 300 (fun _ -> "é")) in
  let message = failure (Error (Peer.Exited {code=1;output=long})) in
  check bool "only the end of the output" true (String.length message < 500);
  check bool "cut where a character starts" true (String.is_valid_utf_8 message)

(* A page that is kept to some hosts can want to go on after it opened. What it
   shows by then is the browser's own page, or nothing that answers, so the host
   is the whole answer. *)
let test_a_read_with_links_says_where_the_page_wanted_to_go () =
  let space = ref "" in
  let peer = peer_in_node ~step:"page.read" ~space in
  let read ~evaluate =
    space := {js|
globalThis.ego = {[Symbol.for("masc-browser.left-for")]: async target => target === "T1" ? "login.test" : null};
const taskSpace = async () => ({ownership: "agent",
  tabs: async () => [{label: "p1", targetId: "T1", openedBy: "agent", active: true}],
  page: () => ({info: async () => ({dialog: null}), evaluate: async () => { |js} ^ evaluate ^ {js| }})});
|js};
    match dispatch peer Live.Page_read (obj ["tabId",`Int 1;"links",`Bool true]) with
    | Ok page -> check string "the host" "login.test" (text (field "leftFor" page));
      check bool "and no page" true (Yojson.Safe.Util.member "text" page = `Null)
    | Error _ -> fail "a page that was stopped on its way has an answer" in
  read ~evaluate:{js|return {answer: JSON.stringify({url: "chrome-error://chromewebdata/", title: "", text: "", chars: 0, truncated: false})};|js};
  read ~evaluate:{js|throw new Error("the page is gone");|js}

let test_a_page_script_error_is_answered_from_the_page () =
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | _ -> answered (obj ["label",str "p1";"answer",obj ["pageError",str "invalid_css_selector"]])) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  check string "what the page threw" "the fixed page script failed in the page: invalid_css_selector"
    (before_effect "a bad selector" (dispatch peer Live.Page_elements (obj ["tabId",`Int 1;"within",str "[["])))

let test_an_answer_past_the_limit_is_refused () =
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | _ -> answered (obj ["label",str "p1";"answer",obj ["answer",`Int 3_000_003]])) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  check bool "names the limit" true
    (String_util.contains_substring (before_effect "a large answer" (dispatch peer Live.Page_read (obj ["tabId",`Int 1])))
       "page_answer_exceeds_ego_answer_limit")

(* An ego viewport is a CDP override on its Page: the URL guard runs first,
   the receipt reads the size the page took, and the answer says the size
   lives with the SDK process and that snapshot refs are stale. *)
let test_viewport_is_a_cdp_override_on_the_page () =
  let asked = ref [] in
  let reply = ref (input_answer ()) in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.viewport" -> !reply
    | other -> failf "unexpected viewport step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let size width height = in_page (obj ["url",str observed_url;"title",str "Slack";
    "innerWidth",`Int width;"innerHeight",`Int height;"devicePixelRatio",`Int 2]) in
  let resize viewport = dispatch peer Live.Page_interact (interact_args (Lane.Set_viewport viewport)) in
  reply := answered (obj ["guard",page_summary;"receipt",size 800 600;"error",`Null]);
  (match resize (Lane.Fit {width=800;height=600}) with
   | Ok receipt ->
     check string "the action" "set_viewport" (text (field "action" receipt));
     check string "the page it was set on" observed_url (text (field "urlBefore" receipt));
     check (pair int int) "the size the page took" (800, 600)
       (to_int (field "innerWidth" receipt), to_int (field "innerHeight" receipt));
     check bool "snapshot refs are stale" true (field "refsInvalidated" receipt = `Bool true);
     check string "the size lives with the SDK process" "ego_sdk_process" (text (field "lifetime" receipt))
   | other -> failf "the viewport was %s" (failure_kind other));
  let sent = List.hd !asked in
  check string "the override names the size" {|{"width":800,"height":600}|} (Yojson.Safe.to_string (field "metrics" sent.args));
  check bool "the guard is the URL guard the BiDi connection runs" true
    (String_util.contains_substring (text (field "guard" sent.args)) Masc.Browser_interaction.url_guard_script);
  check bool "the receipt is its viewport receipt" true
    (String_util.contains_substring (text (field "receipt" sent.args)) Masc.Browser_interaction.viewport_receipt_script);
  reply := answered (obj ["guard",page_summary;"receipt",size 1548 990;"error",`Null]);
  (match resize Lane.Browser_default with
   | Ok receipt ->
     check bool "restoring sends no size" true (field "metrics" (List.hd !asked).args = `Null);
     check bool "and the restored size holds nothing of the process" true
       (not (List.mem_assoc "lifetime" (Yojson.Safe.Util.to_assoc receipt)))
   | other -> failf "the restore was %s" (failure_kind other));
  reply := refused "page_url_changed";
  check string "a page that moved is refused before the override" "page_url_changed"
    (before_effect "a moved page" (resize (Lane.Fit {width=800;height=600})));
  reply := answered (obj ["guard",page_summary;"receipt",size 1548 990;"error",str "Emulation.setDeviceMetricsOverride failed"]);
  check string "a CDP failure leaves the size unknown" "unknown" (failure_kind (resize (Lane.Fit {width=800;height=600})))

(* Location, locale and time zone are CDP overrides on an ego Page. The
   peer sends what was asked with the label it names, passes the page's own
   before and after through, and says the overrides end with the SDK process
   and that the locale reaches Intl only. A step that stopped after another
   took effect is partial; a refusal the script made before any change is
   before effect. *)
let test_emulation_is_a_cdp_override_on_the_page () =
  let asked = ref [] in
  let reply = ref (refused "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.emulation" -> !reply
    | other -> failf "unexpected emulation step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let environment ~locale ~zone ~permission = obj ["origin",str "https://app.slack.com";"locale",str locale;
    "timeZone",str zone;"geolocationPermission",str permission] in
  let emulate interaction = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=1;interaction})) in
  let seoul = Lane.Action.Set_emulation {geolocation=Some {latitude=37.5665;longitude=126.978;accuracy_m=25.};
    locale=Some "fr-FR";timezone=Some "America/New_York"} in
  reply := answered (obj ["applied",`List [str "locale";str "timezone";str "geolocation_grant";str "geolocation"];
    "before",environment ~locale:"ko" ~zone:"Asia/Seoul" ~permission:"prompt";
    "observed",environment ~locale:"fr-FR" ~zone:"America/New_York" ~permission:"granted";
    "geolocationGrant",str "https://app.slack.com";"emulated",`Null]);
  (match emulate seoul with
   | Ok receipt ->
     check string "the action" "set_emulation" (text (field "action" receipt));
     check int "the tab" 1 (Yojson.Safe.Util.to_int (field "tabId" receipt));
     check string "what the page reports afterwards" "America/New_York" (text (field "timeZone" (field "observed" receipt)));
     check string "the origin the grant covers" "https://app.slack.com" (text (field "geolocationGrant" receipt));
     check string "the overrides live with the SDK process" "ego_sdk_process" (text (field "lifetime" receipt));
     check string "the locale reaches Intl only" "intl_only" (text (field "localeScope" receipt))
   | other -> failf "set_emulation was %s" (failure_kind other));
  let sent = List.hd !asked in
  check string "the Page it names" "p1" (text (field "label" sent.args));
  check string "what it asks for" {|{"latitude":37.5665,"longitude":126.978,"accuracy":25.0}|}
    (Yojson.Safe.to_string (field "geolocation" sent.args));
  check (pair string string) "the locale and time zone as asked" ("fr-FR", "America/New_York")
    (text (field "locale" sent.args), text (field "timezone" sent.args));
  check bool "a set is not a clear" true (field "clear" sent.args = `Bool false);
  reply := answered (obj ["applied",`List [str "geolocation";str "locale";str "timezone"];
    "before",environment ~locale:"fr-FR" ~zone:"America/New_York" ~permission:"granted";
    "observed",environment ~locale:"ko" ~zone:"Asia/Seoul" ~permission:"granted";
    "geolocationGrant",`Null;"emulated",`Null]);
  (match emulate Lane.Action.Clear_emulation with
   | Ok receipt ->
     check string "the action" "clear_emulation" (text (field "action" receipt));
     check bool "cleared, with the grant left" true
       (field "cleared" receipt = `Bool true && field "permissionsUnchanged" receipt = `Bool true)
   | other -> failf "clear_emulation was %s" (failure_kind other));
  check bool "a clear asks for nothing else" true
    (let args = (List.hd !asked).args in field "clear" args = `Bool true && field "locale" args = `Null);
  reply := answered (obj ["applied",`List [str "timezone"];
    "failed",obj ["step",str "timezone";"error",str "the page reports Asia/Seoul after the override to America/New_York"];
    "before",environment ~locale:"ko" ~zone:"Asia/Seoul" ~permission:"prompt";
    "observed",environment ~locale:"ko" ~zone:"Asia/Seoul" ~permission:"prompt"]);
  (match emulate (Lane.Action.Set_emulation {geolocation=None;locale=None;timezone=Some "America/New_York"}) with
   | Error (Live.Partial_failure {tab_id; message; _}) ->
     check int "the tab it stopped on" 1 tab_id;
     check bool "it names the step and what the page said" true
       (contains message "timezone: the page reports Asia/Seoul")
   | other -> failf "a time zone the page did not take was %s" (failure_kind other));
  reply := refused "the page knows no time zone \"Mars/Olympus\": Invalid time zone specified: Mars/Olympus";
  check bool "a name the page does not know is refused before any change" true
    (contains (before_effect "an unknown zone" (emulate (Lane.Action.Set_emulation {geolocation=None;locale=None;timezone=Some "Mars/Olympus"})))
       "Mars/Olympus");
  reply := answered (obj ["before",`Null]);
  check string "a receipt without its steps leaves the change unknown" "unknown" (failure_kind (emulate Lane.Action.Clear_emulation));
  let unmanaged = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id=tab_number peer "T9";interaction=seoul})) in
  check string "an operator tab is refused before any change" "before effect" (failure_kind unmanaged)

(* Request blocking is one CDP setting on the Page. The script keeps the
   hosts it blocked, so the receipt lists every host blocked on the tab and an
   unblock counts the hosts it lifted. *)
let test_request_blocking_is_a_cdp_setting_on_the_page () =
  let asked = ref [] in
  let reply = ref (refused "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.block_requests" -> !reply
    | other -> failf "unexpected request blocking step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let act ?(tab_id=1) interaction = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id;interaction})) in
  reply := answered (obj ["blocked",`List [str "ads.example.com";str "cdn.example.com"]]);
  (match act (Lane.Action.Block_requests ["cdn.example.com"]) with
   | Ok receipt ->
     check string "the action" "block_requests" (text (field "action" receipt));
     check int "the tab" 1 (Yojson.Safe.Util.to_int (field "tabId" receipt));
     check (list string) "every host blocked on the tab" ["ads.example.com";"cdn.example.com"]
       (List.map text (Yojson.Safe.Util.to_list (field "blocked" receipt)));
     check string "the blocks live with the SDK process" "ego_sdk_process" (text (field "lifetime" receipt));
     check bool "snapshot refs are stale" true (field "refsInvalidated" receipt = `Bool true);
     check bool "the note says navigations still load" true (contains (text (field "note" receipt)) "Navigations")
   | other -> failf "block_requests was %s" (failure_kind other));
  let sent = List.hd !asked in
  check string "the Page it names" "p1" (text (field "label" sent.args));
  check (list string) "the hosts of this call" ["cdn.example.com"] (List.map text (Yojson.Safe.Util.to_list (field "hosts" sent.args)));
  reply := answered (obj ["unblocked",`Int 2]);
  (match act Lane.Action.Unblock_requests with
   | Ok receipt ->
     check string "the action" "unblock_requests" (text (field "action" receipt));
     check int "the hosts it lifted" 2 (Yojson.Safe.Util.to_int (field "unblocked" receipt));
     check bool "nothing lives on after an unblock" true (field "lifetime" receipt = `Null)
   | other -> failf "unblock_requests was %s" (failure_kind other));
  check bool "an unblock names no hosts" true (field "hosts" (List.hd !asked).args = `Null);
  List.iter (fun (label, value) ->
    reply := answered value;
    check string label "unknown" (failure_kind (act (Lane.Action.Block_requests ["ads.example.com"]))))
    ["a receipt with no hosts leaves the change unknown", obj ["blocked",`List []];
     "an unblock count for a block leaves the change unknown", obj ["unblocked",`Int 0];
     "a receipt with more fields leaves the change unknown", obj ["blocked",`List [str "ads.example.com"];"extra",`Null]];
  reply := failed "Network.setBlockedURLs failed: CDP request timed out";
  check string "a CDP call that threw leaves the change unknown" "unknown"
    (failure_kind (act (Lane.Action.Block_requests ["ads.example.com"])));
  let mail = tab_number peer "T9" in
  let runs = List.length !asked in
  check string "an operator tab is refused before any change" "before effect"
    (failure_kind (act ~tab_id:mail (Lane.Action.Block_requests ["ads.example.com"])));
  check int "and runs no script" runs (List.length !asked)

let test_cookie_writes_go_into_the_ego_profile () =
  let asked = ref [] in
  let reply = ref (refused "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.set_cookie" | "page.delete_cookie" -> !reply
    | other -> failf "unexpected cookie step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let cookie = {Lane.Action.name="session";value="SECRET_VALUE";path="/";secure=true;http_only=true;
                same_site=Some Lane.Action.Lax;max_age_sec=Some 3600} in
  let act ?(tab_id=1) interaction = dispatch peer Live.Page_act (act_args (Lane.Action.On_tab {tab_id;interaction})) in
  reply := answered (cookie_answer ());
  (match act (Lane.Action.Set_cookie cookie) with
   | Ok receipt ->
     check string "the action" "set_cookie" (text (field "action" receipt));
     check string "the host it went to" "app.example.com" (text (field "domain" receipt));
     check bool "with its expiry" true (field "expiry" receipt = `Int 1794043123 && field "sessionCookie" receipt = `Bool false);
     check bool "the value is withheld" true (field "valueWithheld" receipt = `Bool true);
     check bool "and never in the receipt" false (contains (Yojson.Safe.to_string receipt) "SECRET_VALUE");
     check string "the cookie lives in the ego profile" "ego_profile" (text (field "lifetime" receipt));
     check bool "the note names the operator's profile" true (contains (text (field "note" receipt)) "operator's ego profile")
   | other -> failf "set_cookie was %s" (failure_kind other));
  let sent = List.hd !asked in
  check string "the Page it names" "p1" (text (field "label" sent.args));
  check string "a set" "set" (text (field "kind" sent.args));
  check string "the value goes to the browser" "SECRET_VALUE" (text (field "value" sent.args));
  check bool "with its lifetime and SameSite" true (field "maxAgeSec" sent.args = `Int 3600 && field "sameSite" sent.args = str "Lax");
  check bool "and no domain" true (field "domain" sent.args = `Null);
  reply := answered (obj ["deleted",`List [obj ["domain",str "app.example.com";"path",str "/"];obj ["domain",str ".example.com";"path",str "/"]]]);
  (match act (Lane.Action.Delete_cookie "session") with
   | Ok receipt ->
     check string "the action" "delete_cookie" (text (field "action" receipt));
     check (list string) "every cookie of that name it deleted" ["app.example.com/";".example.com/"]
       (List.map (fun row -> text (field "domain" row) ^ text (field "path" row)) (Yojson.Safe.Util.to_list (field "deleted" receipt)))
   | other -> failf "delete_cookie was %s" (failure_kind other));
  check string "a delete" "delete" (text (field "kind" (List.hd !asked).args));
  List.iter (fun (label, value) ->
    reply := answered value;
    check string label "unknown" (failure_kind (act (Lane.Action.Set_cookie cookie))))
    ["another name leaves the write unknown", cookie_answer ~name:"other" ();
     "another path leaves the write unknown", cookie_answer ~path:"/app" ();
     "a domain cookie leaves the write unknown", cookie_answer ~domain:".example.com" ();
     "a value in the answer leaves the write unknown", cookie_answer ~extra:["value",str "SECRET_VALUE"] ();
     "an expiry on a session cookie leaves the write unknown", obj ["name",str "session";"domain",str "app.example.com";"path",str "/";"secure",`Bool true;"httpOnly",`Bool true;"session",`Bool true;"expiry",`Int 1;"replaced",`Bool false]];
  List.iter (fun (label, value) ->
    reply := answered value;
    check string label "unknown" (failure_kind (act (Lane.Action.Delete_cookie "session"))))
    ["a deleted row with a value leaves the delete unknown", obj ["deleted",`List [obj ["domain",str "a";"path",str "/";"value",str "x"]]];
     "a delete without its list leaves it unknown", obj []];
  reply := refused "the browser refused the cookie (Network.setCookie answered success false)";
  check string "a refused cookie changed nothing" "before effect" (failure_kind (act (Lane.Action.Set_cookie cookie)));
  reply := failed "Network.setCookie failed: CDP request timed out";
  (match act (Lane.Action.Set_cookie cookie) with
   | Error (Live.Outcome_unknown detail) ->
     check bool "a CDP call that threw says how to find out" true (contains detail "read_storage")
   | other -> failf "a thrown setCookie was %s" (failure_kind other));
  let mail = tab_number peer "T9" in
  let runs = List.length !asked in
  check string "an operator tab is refused before any change" "before effect"
    (failure_kind (act ~tab_id:mail (Lane.Action.Delete_cookie "session")));
  check int "and runs no script" runs (List.length !asked)

(* The answer is rebuilt from what was parsed: a cookie value, or any field
   the script does not name, is refused instead of passed on. *)
let test_storage_names_withhold_every_value () =
  let asked = ref [] in
  let reply = ref (refused "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.cookies" -> !reply
    | other -> failf "unexpected storage step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let read ?(tab_id=1) () = dispatch peer Live.Page_cookies (obj ["tabId",`Int tab_id]) in
  let plain_fields = ["name",str "theme";"domain",str "app.slack.com";"path",str "/";"secure",`Bool false;"httpOnly",`Bool false] in
  let plain = obj plain_fields in
  let session = obj ["name",str "d";"domain",str ".slack.com";"path",str "/";"secure",`Bool true;"httpOnly",`Bool true;
    "sameSite",str "Lax";"expiry",`Int 1794018557] in
  reply := answered (storage_answer ~cookies:[session;plain] ());
  (match read () with
   | Ok answer ->
     check int "the tab" 1 (Yojson.Safe.Util.to_int (field "tabId" answer));
     check (list string) "each cookie's name and the attributes that scope it"
       (List.map Yojson.Safe.to_string [session;plain])
       (List.map Yojson.Safe.to_string (Yojson.Safe.Util.to_list (field "cookies" answer)));
     check int "how many the page sees" 2 (Yojson.Safe.Util.to_int (field "total" answer));
     check bool "cookie values are withheld" true (field "valuesWithheld" answer = `Bool true);
     check bool "storage values are withheld" true (field "storageValuesWithheld" answer = `Bool true);
     check string "the storage names as the page answered them"
       (Yojson.Safe.to_string (field "storage" (storage_answer ()))) (Yojson.Safe.to_string (field "storage" answer))
   | other -> failf "the storage read was %s" (failure_kind other));
  let sent = List.hd !asked in
  check string "the Page it names" "p1" (text (field "label" sent.args));
  check string "the limits it sends" {|{"cookies":200,"names":100,"nameChars":200,"indexedDbWaitMs":2000}|}
    (Yojson.Safe.to_string (field "limits" sent.args));
  reply := answered (storage_answer ~cookies:(List.init 200 (fun _ -> plain)) ~total:250 ());
  (match read () with
   | Ok answer ->
     check int "the first 200 cookies" 200 (List.length (Yojson.Safe.Util.to_list (field "cookies" answer)));
     check int "with the total past them" 250 (Yojson.Safe.Util.to_int (field "total" answer))
   | other -> failf "a long cookie list was %s" (failure_kind other));
  List.iter (fun (label, value) ->
    reply := answered value;
    check string label "before effect" (failure_kind (read ())))
    ["a cookie with its value is refused", storage_answer ~cookies:[obj (plain_fields @ ["value",str "secret"])] ();
     "a sameSite the browser does not name is refused", storage_answer ~cookies:[obj (plain_fields @ ["sameSite",str "lax"])] ();
     "fewer cookies than the total explains is refused", storage_answer ~cookies:[plain] ~total:2 ();
     "more keys than the count is refused",
       storage_answer ~local:(obj ["count",`Int 1;"keys",`List [str "a";str "b"];"truncated",`Bool false]) ();
     "a cut the count does not explain is refused",
       storage_answer ~local:(obj ["count",`Int 1;"keys",`List [str "a"];"truncated",`Bool true]) ();
     "an answer with more fields is refused",
       (match storage_answer () with `Assoc fields -> obj (fields @ ["extra",`Null]) | other -> other)];
  reply := failed "Network.getCookies failed: CDP request timed out";
  check string "a CDP call that threw is a failed read" "before effect" (failure_kind (read ()));
  let mail = tab_number peer "T9" in
  let runs = List.length !asked in
  check string "an operator tab is refused" "before effect" (failure_kind (read ~tab_id:mail ()));
  check string "a read without a tab is refused" "before effect" (failure_kind (dispatch peer Live.Page_cookies (obj [])));
  check int "and neither runs a script" runs (List.length !asked)

let response_headers = "responseHeaders",obj ["names",`List [str "Content-Type"];"total",`Int 1]

(* The answer is rebuilt from what was parsed: a row whose address keeps a
   user, a fragment or a query value, or a field the script does not name, is
   refused instead of passed on. *)
let test_network_log_rebuilds_every_row () =
  let asked = ref [] in
  let reply = ref (refused "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.network" -> !reply
    | other -> failf "unexpected network step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let read ?(tab_id=1) () = dispatch peer Live.Page_network (obj ["tabId",`Int tab_id]) in
  let rows = [
    network_row ();
    network_row ~state:["state",str "responded";"status",`Int 200;"mimeType",str "text/plain";response_headers] ();
    network_row ~state:["state",str "completed";"status",`Int 302;"mimeType",str "";"bytesReceived",`Int 171;response_headers] ();
    network_row ~state:["state",str "failed";"error",str "blocked: inspector"] ();
    network_row ~url:"data:" ~cut:true () ] in
  reply := answered (network_answer ~rows ());
  (match read () with
   | Ok answer ->
     check int "the tab" 1 (Yojson.Safe.Util.to_int (field "tabId" answer));
     check (list string) "every row as the script answered it"
       (List.map Yojson.Safe.to_string rows)
       (List.map Yojson.Safe.to_string (Yojson.Safe.Util.to_list (field "requests" answer)));
     check string "the counts" {|{"count":0,"last":null}|} (Yojson.Safe.to_string (field "malformedEvents" answer))
   | other -> failf "the network read was %s" (failure_kind other));
  check string "the Page it names" "p1" (text (field "label" (List.hd !asked).args));
  reply := answered (network_answer ~rows:[]
    ~malformed:(obj ["count",`Int 2;"last",str "Network.loadingFinished: finished without a response or encodedDataLength"]) ());
  (match read () with
   | Ok answer -> check int "malformed events are counted" 2 (Yojson.Safe.Util.to_int (field "count" (field "malformedEvents" answer)))
   | other -> failf "a log with malformed events was %s" (failure_kind other));
  List.iter (fun (label, value) ->
    reply := answered value;
    check string label "before effect" (failure_kind (read ())))
    ["a query value is refused", network_answer ~rows:[network_row ~url:"http://a.test/x?token=secret" ()] ();
     "a user in the address is refused", network_answer ~rows:[network_row ~url:"http://user:pw@a.test/x" ()] ();
     "a fragment is refused", network_answer ~rows:[network_row ~url:"http://a.test/x#t" ()] ();
     "a host the uri library cannot read is refused",
       network_answer ~rows:[network_row ~url:"https://99999999999999999999.example.com/x" ()] ();
     "a scheme-only address not marked cut is refused", network_answer ~rows:[network_row ~url:"data:" ()] ();
     "header values instead of names are refused",
       network_answer ~rows:[obj ["method",str "GET";"url",str "http://a.test/";"urlCut",`Bool false;"timestamp",`Int 1;
         "requestHeaders",obj ["Cookie",str "secret"];"state",str "pending"]] ();
     "more header names than the total is refused",
       network_answer ~rows:[obj ["method",str "GET";"url",str "http://a.test/";"urlCut",`Bool false;"timestamp",`Int 1;
         "requestHeaders",obj ["names",`List [str "a";str "b"];"total",`Int 1];"state",str "pending"]] ();
     "a state the script does not name is refused", network_answer ~rows:[network_row ~state:["state",str "done"] ()] ();
     "a completed row without its byte count is refused",
       network_answer ~rows:[network_row ~state:["state",str "completed";"status",`Int 200;"mimeType",str "";response_headers] ()] ();
     "a malformed count without its reason is refused", network_answer ~malformed:(obj ["count",`Int 1;"last",`Null]) ();
     "more rows than the log keeps is refused",
       network_answer ~rows:(List.init (Masc.Browser_ego_page_events.requests_limit + 1) (fun _ -> network_row ())) ();
     "an answer with more fields is refused",
       (match network_answer () with `Assoc fields -> obj (fields @ ["extra",`Null]) | other -> other)];
  reply := failed "the tab's network log was not read: ego returned a non-array event buffer";
  check string "a drain that threw is a failed read" "before effect" (failure_kind (read ()));
  let mail = tab_number peer "T9" in
  let runs = List.length !asked in
  check string "an operator tab is refused" "before effect" (failure_kind (read ~tab_id:mail ()));
  check string "a read without a tab is refused" "before effect" (failure_kind (dispatch peer Live.Page_network (obj [])));
  check int "and neither runs a script" runs (List.length !asked)

(* ego's buffer empties on every drain, so one shared drain reads it and the
   step scripts that need events call it. *)
let test_one_drain_reads_the_event_buffer () =
  let count text part =
    let width = String.length part in
    let rec from index found =
      if index + width > String.length text then found
      else from (index + 1) (if String.sub text index width = part then found + 1 else found) in
    from 0 0 in
  check int "the shared drain reads ego's buffer once" 1 (count Masc.Browser_ego_page_events.script ".events()");
  List.iter (fun (name, script) ->
    check int (name ^ " never reads ego's buffer itself") 0 (count script ".events()");
    check bool (name ^ " drains through mascPageEvents") true (contains script "mascPageEvents(page)"))
    ["the workflow", Masc.Browser_ego_workflow.script; "native typing", Masc.Browser_ego_raw_type.script];
  check int "the console read never reads ego's buffer itself" 0
    (count (Masc.Browser_ego_console.script ~answer_units:1000) ".events()")

(* The answer is rebuilt from what was parsed. An answer masc cannot read
   does not say whether the hiding came back on, so it is an unknown outcome;
   a failure after the hiding came back on changed nothing. *)
let test_console_read_rebuilds_every_entry () =
  let asked = ref [] in
  let reply = ref (refused "no reply set") in
  let peer = opened (fun sent ->
    asked := sent :: !asked;
    match sent.step with
    | "tabs.list" -> answered tabs
    | "page.console" -> !reply
    | other -> failf "unexpected console step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let read ?(tab_id=1) () = dispatch peer Live.Page_console (obj ["tabId",`Int tab_id]) in
  let entries = [
    console_entry ();
    console_entry ~level:"warning" ~text:"load-warn" ();
    console_entry ~kind:"javascript" ~level:"error" ~text:"Uncaught Error: load-uncaught\n    at http://127.0.0.1:18776/page:5:31" ();
    console_entry ~text:(String.concat "" (List.init 1333 (fun _ -> "\xea\xb0\x80"))) ~cut:true () ] in
  reply := answered (console_answer ~entries ());
  (match read () with
   | Ok answer ->
     check int "the tab" 1 (Yojson.Safe.Util.to_int (field "tabId" answer));
     check (list string) "every entry as the script answered it"
       (List.map Yojson.Safe.to_string entries)
       (List.map Yojson.Safe.to_string (Yojson.Safe.Util.to_list (field "entries" answer)));
     check string "the hiding window" {|{"offMs":8,"restored":true}|} (Yojson.Safe.to_string (field "hiding" answer))
   | other -> failf "the console read was %s" (failure_kind other));
  check string "the Page it names" "p1" (text (field "label" (List.hd !asked).args));
  reply := answered (console_answer ~hiding:(obj ["offMs",`Int 12;"restored",`Bool false;"error",str "egoAutomated.enable failed"]) ());
  (match read () with
   | Ok answer -> check bool "hiding left off says so" true (contains (Yojson.Safe.to_string (field "hiding" answer)) "is still off")
   | other -> failf "a read that left the hiding off was %s" (failure_kind other));
  List.iter (fun (label, value) ->
    reply := answered value;
    check string label "unknown" (failure_kind (read ())))
    ["a kind the script does not name is refused", console_answer ~entries:[console_entry ~kind:"network" ()] ();
     "an uncaught error at another level is refused", console_answer ~entries:[console_entry ~kind:"javascript" ~level:"log" ()] ();
     "a text past the byte limit is refused",
       console_answer ~entries:[console_entry ~text:(String.make (Masc.Browser_ego_console.text_bytes_limit + 1) 'x') ~cut:true ()] ();
     "a text that is not UTF-8 is refused", console_answer ~entries:[console_entry ~text:"\xff" ()] ();
     "hiding restored with an error is refused",
       console_answer ~hiding:(obj ["offMs",`Int 1;"restored",`Bool true;"error",str "x"]) ();
     "more entries than the read answers is refused",
       console_answer ~entries:(List.init (Masc.Browser_ego_console.entries_limit + 1) (fun _ -> console_entry ())) ();
     "an answer with more fields is refused",
       (match console_answer () with `Assoc fields -> obj (fields @ ["extra",`Null]) | other -> other)];
  reply := refused "the tab's console was not read: Runtime.enable failed; ego's console hiding was off for 4 ms and is on again";
  check string "a failure after the hiding came back on changed nothing" "before effect" (failure_kind (read ()));
  reply := failed "the tab's console was not read: Runtime.enable failed; ego's console hiding was not turned back on: gone";
  (match read () with
   | Error (Live.Outcome_unknown message) ->
     check bool "hiding that may be off is an unknown outcome that says so" true (contains message "may still be off")
   | other -> failf "a read that may have left the hiding off was %s" (failure_kind other));
  let mail = tab_number peer "T9" in
  let runs = List.length !asked in
  check string "an operator tab is refused" "before effect" (failure_kind (read ~tab_id:mail ()));
  check string "a read without a tab is refused" "before effect" (failure_kind (dispatch peer Live.Page_console (obj [])));
  check int "and neither runs a script" runs (List.length !asked)

let test_capture_reads_and_removes_the_file () =
  let directory = capture_directory () in
  let written = ref [] in
  let shot ?(image=png) ?(after_width=800) () = opened ~capture_directory:directory (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.capture" ->
      let path = text (field "path" sent.args) in
      check string "into the capture directory" directory (Filename.dirname path);
      Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel image);
      written := path :: !written;
      answered (obj ["label",str "p1";"path",str path;
        "before",(state ~url:"https://app.slack.com/" ~width:800);
        "after",(state ~url:"https://app.slack.com/" ~width:after_width)])
    | other -> failf "unexpected step %s" other) in
  let capture peer = ignore (dispatch peer Live.Tabs_list (obj [])); dispatch peer Live.Page_capture (obj ["tabId",`Int 1]) in
  let removed () = List.for_all (fun path -> not (Sys.file_exists path)) !written in
  (match capture (shot ()) with
   | Ok reply ->
     check string "the image" (Base64.encode_string png) (text (field "data" reply));
     check string "mime" "image/png" (text (field "mimeType" reply));
     check int "tabId" 1 (Yojson.Safe.Util.to_int (field "tabId" reply))
   | Error _ -> fail "the capture failed");
  check bool "the file is removed" true (removed ());
  check string "a viewport that moved" "viewport_changed_during_capture"
    (before_effect "a moved viewport" (capture (shot ~after_width:900 ())));
  check bool "removed after a refusal" true (removed ());
  check string "not a PNG" "ego wrote a screenshot that is not a PNG"
    (before_effect "a JPEG" (capture (shot ~image:"\255\216\255" ())));
  check bool "removed after a bad image" true (removed ())

(* Execute the generated capture script against a Page stand-in, including its
   actual screenshot call and file write. This proves the adapter boundary,
   not the installed SDK's rendering or a real browser's pixels. *)
let test_native_capture_options_and_owned_file () =
  let directory = capture_directory () in
  let expected = ref (obj []) and image = ref png and echo = ref None in
  let written = ref [] in
  let observed_state = state ~url:"https://app.slack.com/" ~width:800 in
  let run ~window_s script =
    match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered tabs
    | other -> failf "capture must use the native runner, got bounded step %s" other in
  let run_native script =
    let sent = sent_of ~window_s:0. script in
    check string "native capture step" "page.capture" sent.step;
    check bool "exact native arguments" true (field "options" sent.args = !expected);
    let path = text (field "path" sent.args) in
    check string "broker owns the output directory" directory (Filename.dirname path);
    written := path :: !written;
    let stand_in = Printf.sprintf {js|
import {writeFileSync} from 'node:fs';
const page = {
  info: async () => ({url: 'https://app.slack.com/'}),
  evaluate: async () => (%s),
  screenshot: async options => {
    console.log('capture-options ' + JSON.stringify(options));
    writeFileSync(options.path, Buffer.from(%s, 'base64'));
    return options.path;
  },
};
const taskSpace = async () => ({ownership: 'agent',
  tabs: async () => [{label:'p1', targetId:'T1', openedBy:'agent'}], page: () => page});
|js} (Yojson.Safe.to_string observed_state)
      (Yojson.Safe.to_string (str (Base64.encode_string !image))) in
    let output = in_node (stand_in ^ script) in
    let screenshot_options = match List.find_opt (String.starts_with ~prefix:"capture-options ")
        (String.split_on_char '\n' output) with
      | Some line -> Yojson.Safe.from_string (after ~prefix:"capture-options " line)
      | None -> fail "the native Page.screenshot method was not called" in
    let screenshot_fields = match screenshot_options with `Assoc fields -> fields | _ -> fail "options must be an object" in
    check string "Page.screenshot receives the host path" path (text (field "path" screenshot_options));
    (* JSON.stringify prints integral coordinates without a decimal point. The
       strict native codec compares their values and still rejects extra fields. *)
    check bool "Page.screenshot receives exactly the native options" true
      (Lane.Capture.of_json (obj (List.remove_assoc "path" screenshot_fields)) = Lane.Capture.of_json !expected);
    match !echo with
    | None -> Ok output
    | Some options -> answered (obj ["label",str "p1";"path",str path;
        "before",observed_state;"after",observed_state;"captureOptions",options]) in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:directory with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let capture () = dispatch peer Live.Page_capture (obj ["tabId",`Int 1;"options",!expected]) in
  let removed () = check bool "only owned capture files are consumed" true
      (List.for_all (fun path -> not (Sys.file_exists path)) !written) in
  List.iter (fun options ->
    expected := options;
    (match capture () with
     | Ok reply ->
       check bool "native receipt retains the exact requested options" true (field "captureOptions" reply = options);
       check string "native PNG bytes" (Base64.encode_string png) (text (field "data" reply));
       (match reply with
        | `Assoc fields -> check bool "native capture has no pointer viewport" false (List.mem_assoc "viewport" fields)
        | _ -> fail "capture did not return an object")
     | Error _ -> fail "native capture failed");
    removed ()) [obj []; obj ["fullPage",`Bool true;"scale",str "css";"raw",`Bool false];
      obj ["fullPage",`Bool false;"clip",obj ["x",`Float 4.5;"y",`Float 8.;
        "width",`Float 100.;"height",`Float 90.;"scale",`Float 2.];"raw",`Bool true]];
  echo := Some (obj []);
  check string "a different native option receipt is rejected" "ego answered different native screenshot options"
    (before_effect "mismatched capture options" (capture ()));
  removed ();
  echo := None;
  image := png ^ String.make (Masc.Keeper_vision_tool.max_image_bytes ()) '\000';
  check string "Vision's configured image boundary applies before publication" "screenshot exceeds Vision image size limit"
    (before_effect "oversized native PNG" (capture ()));
  removed ()

let suites =
  [ ( "reads and overrides"
    , [ test_case "an ego viewport is a CDP override on its Page" `Quick test_viewport_is_a_cdp_override_on_the_page
      ; test_case "ego location, locale and time zone are CDP overrides on its Page" `Quick test_emulation_is_a_cdp_override_on_the_page
      ; test_case "ego request blocking is a CDP setting on its Page" `Quick test_request_blocking_is_a_cdp_setting_on_the_page
      ; test_case "ego cookie writes go into the operator's ego profile" `Quick test_cookie_writes_go_into_the_ego_profile
      ; test_case "ego storage names withhold every value" `Quick test_storage_names_withhold_every_value
      ; test_case "ego network log rebuilds every row" `Quick test_network_log_rebuilds_every_row
      ; test_case "one drain reads the ego event buffer" `Quick test_one_drain_reads_the_event_buffer
      ; test_case "ego console read rebuilds every entry" `Quick test_console_read_rebuilds_every_entry
      ; test_case "reads run the shared page scripts" `Quick test_reads_run_the_shared_page_scripts
      ; test_case "refusals run no script" `Quick test_refusals_run_no_script
      ; test_case "answers outside the frame are refused" `Quick test_answers_outside_the_frame
      ; test_case "a read with links says where the page wanted to go" `Quick test_a_read_with_links_says_where_the_page_wanted_to_go
      ; test_case "a page script error is answered from the page" `Quick test_a_page_script_error_is_answered_from_the_page
      ; test_case "an answer past the limit is refused" `Quick test_an_answer_past_the_limit_is_refused
      ; test_case "a capture reads and removes its file" `Quick test_capture_reads_and_removes_the_file
      ; test_case "native captures preserve options and consume owned files" `Quick test_native_capture_options_and_owned_file
      ] )
  ]
