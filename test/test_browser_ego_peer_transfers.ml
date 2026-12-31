open Alcotest
open Test_browser_ego_peer_fixture

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Lane = Browser_lane

(* A step arms its tab's download wait and acts through one Page handle. The
   stand-in hands out a new handle for every task.page call, as ego's lazy
   handles are distinct objects, and names the handle each call went
   through. Each step runs in a new node process, so each arms the wait. *)
let one_handle_stand_in = {js|
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
let made = 0;
const handle = label => {
  const id = ++made;
  return {
    label,
    info: async () => ({url: "https://a.test/", title: "A", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
    goto: async () => { seen.push("navigate " + id); },
    reload: async () => { seen.push("navigate " + id); },
    waitForEvent: name => { seen.push(name + " " + id); return new Promise(() => {}); },
  };
};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", targetId: "T1", openedBy: "agent", url: "https://a.test/", title: "A", active: true},
    {label: "p2", targetId: "T2", openedBy: "agent", url: "https://a.test/", title: "A", active: false}],
  page: label => handle(label),
  newPage: async () => handle("p2"),
});
|js}

let test_a_step_arms_its_download_wait_on_the_handle_it_acts_through () =
  let output = ref "" in
  let run ~window_s script = match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"A" ~url:"https://a.test/" ~active:true ()])
    | "page.open" | "page.goto" | "page.reload" -> output := in_node (one_handle_stand_in ^ script); Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let handles_of case verb args =
    (match dispatch peer verb args with
     | Ok _ -> ()
     | other -> failf "%s was %s" case (failure_kind other));
    let seen = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
      | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
      | None -> failf "%s: the stand-in did not say what it saw" case in
    let through call = List.filter_map (fun line -> match String.split_on_char ' ' line with
      | [name; id] when String.equal name call -> Some id
      | _ -> None) seen in
    check (list string) (case ^ ": the download wait and the navigation go through one handle")
      (through "download") (through "navigate");
    check int (case ^ ": one download wait") 1 (List.length (through "download")) in
  handles_of "a move" Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://a.test/report.csv"]);
  handles_of "a reload" Live.Page_act (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Reload}));
  handles_of "a new tab" Live.Page_act (act_args (Lane.Action.Open_tab {url="https://a.test/report.csv";reach=Lane.Action.Anywhere}))

(* A listing answers ego's rows as Browser_downloads rows. A completed file in
   the connection's folder is published once and carried as its artifact; a
   failed publication is said on the row and tried again; a row the wait
   could not have written is refused. *)
let test_downloads_are_listed_and_published_once () =
  let root = Unix.realpath (capture_directory ()) in
  let saved = "1b000000-0000-4000-8000-0000000000a1" and pending = "1b000000-0000-4000-8000-0000000000a2"
  and broken = "1b000000-0000-4000-8000-0000000000a3" in
  let saved_path = Filename.concat root saved in
  Out_channel.with_open_bin saved_path (fun channel -> Out_channel.output_string channel "report");
  let published = ref [] and busy = ref true in
  let downloads = {Peer.root; publish = (fun path ->
    published := path :: !published;
    if !busy then Error "the broker is busy" else Ok (obj ["downloadSnapshot",str "snapshot-1"]))} in
  let row ?(path=`Null) ?(reason=`Null) ~id ~state name = obj ["id",str id;"label",str "p1";"source",str "native_download";
    "url",str ("https://example.test/" ^ name);"suggestedFilename",str name;"state",str state;"path",path;"reason",reason] in
  let rows = ref [] and asked = ref [] in
  let peer = opened ~downloads (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.downloads" -> asked := sent.args :: !asked;
      answered (obj ["since",str "2026-10-23T09:00:00.000Z";"rows",`List !rows])
    | other -> failf "unexpected step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let read () = dispatch peer Live.Page_downloads (obj ["tabId",`Int 1]) in
  let listed () = match read () with
    | Ok listing -> listing
    | Error (Live.Before_effect detail | Live.Outcome_unknown detail | Live.Observed_failure {message=detail;_} | Live.Partial_failure {message=detail;_}) ->
      failf "the listing failed: %s" detail in
  rows := [row ~id:saved ~state:"completed" ~path:(str saved_path) "report.txt";
           row ~id:pending ~state:"pending" "big.zip";
           row ~id:broken ~state:"interrupted" ~reason:(str "network failed") "broken.txt"];
  let downloads_of listing = Yojson.Safe.Util.to_list (field "downloads" listing) in
  (match downloads_of (listed ()) with
   | first :: _ -> check string "a failed publication is said on its row" "the broker is busy" (text (field "artifactError" first))
   | [] -> fail "the listing has no rows");
  busy := false;
  let listing = listed () in
  ignore (listed ());
  check (list string) "the saved file was published on the next read, then kept" [saved_path; saved_path] !published;
  check int "for its tab" 1 (Yojson.Safe.Util.to_int (field "tabId" listing));
  check string "since when the page was watched" "2026-10-23T09:00:00.000Z" (text (field "watchingSince" listing));
  (match downloads_of listing with
   | [completed; waiting; failed] ->
     check string "completed" "completed" (text (field "status" completed));
     check string "its artifact" {|{"downloadSnapshot":"snapshot-1"}|} (Yojson.Safe.to_string (field "artifact" completed));
     check int "its size" 6 (Yojson.Safe.Util.to_int (field "bytes" completed));
     check string "its name" "report.txt" (text (field "suggestedFilename" completed));
     check string "its tab as the context" "1" (text (field "context" completed));
     check string "pending" "pending" (text (field "status" waiting));
     check bool "a pending row has no artifact" true (field "artifact" waiting = `Null);
     check string "interrupted" "interrupted" (text (field "status" failed));
     check string "and why" "network failed" (text (field "reason" failed))
   | other -> failf "the listing has %d rows" (List.length other));
  check string "the script names the connection's folder" root (text (field "downloads" (List.hd !asked)));
  let refused rows_now = rows := rows_now; before_effect "an unreadable listing" (read ()) in
  check bool "a file outside the folder is refused" true
    (String_util.contains_substring
       (refused [row ~id:saved ~state:"completed" ~path:(str "/tmp/report.txt") "report.txt"]) "outside the connection's download folder");
  check bool "an id that is not a UUID is refused" true
    (String_util.contains_substring
       (refused [row ~id:"../escape" ~state:"pending" "report.txt"]) "not a UUID");
  let runs = List.length !asked in
  check bool "a listing names its tab" true
    (String_util.contains_substring (before_effect "a listing without a tab" (dispatch peer Live.Page_downloads (obj []))) "tabId");
  check int "and runs nothing without one" runs (List.length !asked)

(* The download wait and the listing in node, against a stand-in for ego with
   one agent page. [fire] starts a download there, [fail] fails the armed
   wait while the page stays open, [close] closes the page.
   Steps run one after another in one node process, as in one ego process;
   a step whose answer the case does not read prints nothing. *)
let download_stand_in = {js|
const fs = await import("node:fs");
const nodePath = await import("node:path");
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
let waiting = [];
let open = true;
const page = {
  info: async () => ({url: "https://example.test/", title: "Files", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
  goto: async () => { seen.push("goto"); },
  waitForEvent: (name, options) => {
    seen.push("wait " + name + " " + options.timeout);
    if (name !== "download") return new Promise(() => {});
    return new Promise((resolve, reject) => waiting.push({resolve, reject}));
  },
};
const download = (name, failure) => ({
  url: () => "https://example.test/" + name,
  suggestedFilename: () => name,
  saveAs: async path => {
    seen.push("save");
    if (failure === null) { fs.mkdirSync(nodePath.dirname(path), {recursive: true}); fs.writeFileSync(path, "contents of " + name); }
  },
  failure: async () => failure,
  delete: async () => { seen.push("delete"); },
});
const fire = (name, failure) => { const armed = waiting; waiting = []; armed.forEach(wait => wait.resolve(download(name, failure))); };
const fail = () => { const armed = waiting; waiting = []; armed.forEach(wait => wait.reject(new Error("Target crashed"))); };
const close = () => { open = false; const armed = waiting; waiting = []; armed.forEach(wait => wait.reject(new Error("No target with given id found"))); };
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => open ? [{label: "p1", openedBy: "agent", url: "https://example.test/", title: "Files", targetId: "T1", active: true}] : [],
  page: () => page,
});
const settle = () => new Promise(resolve => setTimeout(resolve, 20));
const quiet = console.log;
|js}

let test_the_download_wait_runs_in_node () =
  let root = Unix.realpath (capture_directory ()) in
  let published = ref [] in
  let downloads = {Peer.root; publish = (fun path -> published := path :: !published; Ok (obj ["downloadSnapshot",str "snapshot-1"]))} in
  let program = ref [download_stand_in] and output = ref "" in
  let silent script = "console.log = () => {};\n{\n" ^ script ^ "\n}\nconsole.log = quiet;" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Files" ~url:"https://example.test/" ~active:true ()])
    | "page.goto" -> program := silent script :: !program;
      answered (obj ["error",`Null;"tab",obj ["url",str "https://example.test/";"title",str "Files"];"downloads",`List []])
    | "page.downloads" ->
      output := in_node (String.concat "\n" (List.rev (("{\n" ^ script ^ "\n}") :: !program)));
      Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let goto () = match dispatch peer Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://example.test/"]) with
    | Ok _ -> () | Error _ -> fail "the move failed" in
  let between line = program := line :: !program in
  goto ();
  between "fire(\"report.txt\", null); await settle();";
  goto ();
  between "fire(\"broken.txt\", \"network failed\"); await settle(); fail(); await settle();";
  goto ();
  between "close(); await settle();";
  let listing = match dispatch peer Live.Page_downloads (obj ["tabId",`Int 1]) with
    | Ok listing -> listing
    | Error (Live.Before_effect detail | Live.Outcome_unknown detail | Live.Observed_failure {message=detail;_} | Live.Partial_failure {message=detail;_}) ->
      failf "the listing failed: %s" detail in
  let seen = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
    | None -> fail "the stand-in did not say what it saw" in
  let count name = List.length (List.filter (String.equal name) seen) in
  let waits = List.filter (String.starts_with ~prefix:"wait download ") seen in
  check int "one wait on the page, armed again after each download and by the step after a failed wait, not after the page closed"
    4 (List.length waits);
  check bool "each with a timeout ego accepts" true
    (List.for_all (fun wait -> int_of_string (after ~prefix:"wait download " wait) > 0) waits);
  check int "the moves ran" 3 (count "goto");
  check int "both downloads were saved" 2 (count "save");
  check int "and ego's own copies deleted" 2 (count "delete");
  check bool "watched since a time" true (match field "watchingSince" listing with `String _ -> true | _ -> false);
  match Yojson.Safe.Util.to_list (field "downloads" listing) with
  | [completed; failed] ->
    let path = text (field "path" completed) in
    check bool "the file is in the connection's folder" true (String.starts_with ~prefix:(root ^ "/") path);
    check string "with what the browser saved" "contents of report.txt" (In_channel.with_open_bin path In_channel.input_all);
    check (list string) "and was published" [path] !published;
    check string "its artifact" {|{"downloadSnapshot":"snapshot-1"}|} (Yojson.Safe.to_string (field "artifact" completed));
    check string "its name" "report.txt" (text (field "suggestedFilename" completed));
    check string "the failed one" "interrupted" (text (field "status" failed));
    check string "says why" "network failed" (text (field "reason" failed))
  | other -> failf "the listing has %d rows" (List.length other)

(* A move to a file's address does not move the page: ego's page.goto rejects
   with the browser's abort and the download starts on that tab. The answer
   names the download the step started, so the abort does not read as a bare
   failure. The goto script runs in node against the download stand-in. *)
let test_a_move_to_a_file_reports_the_download_it_started () =
  let root = Unix.realpath (capture_directory ()) in
  let downloads = {Peer.root; publish = (fun _ -> Ok (obj ["downloadSnapshot",str "snapshot-1"]))} in
  let aborting = {js|
page.goto = async () => { seen.push("goto"); fire("report.csv", null); await settle(); throw new Error("page.goto failed: net::ERR_ABORTED"); };
|js} in
  let reply = ref (fun script -> answered (obj ["script",str script])) in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Files" ~url:"https://example.test/" ~active:true ()])
    | "page.goto" | "page.open" -> !reply script
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let goto () = dispatch peer Live.Page_goto (obj ["tabId",`Int 1;"url",str "https://example.test/report.csv"]) in
  reply := (fun script -> Ok (in_node (download_stand_in ^ aborting ^ script)));
  (match goto () with
   | Error (Live.Partial_failure {tab_id; message; receipt}) ->
     check int "the tab that took the download" 1 tab_id;
     check string "where the tab still is" "https://example.test/" (text (field "url" receipt));
     (match Yojson.Safe.Util.to_list (field "downloads" receipt) with
      | [started] ->
        check string "the file it started" "report.csv" (text (field "suggestedFilename" started));
        check bool "by the id its download list uses, a UUID the answer had to carry" true (text (field "downloadId" started) <> "")
      | other -> failf "the receipt names %d downloads" (List.length other));
     check bool "the message says where the file is" true (String_util.contains_substring message "read that tab's downloads")
   | other -> failf "a move to a file was %s" (failure_kind other));
  let moved downloads = answered (obj ["error",`Null;"tab",obj ["url",str "https://example.test/";"title",str "Files"];"downloads",downloads]) in
  List.iter (fun (case, answer) ->
      reply := (fun _ -> answer);
      check string case "unknown" (failure_kind (goto ())))
    ["an answer without the downloads it started", answered (obj ["error",`Null;"tab",obj ["url",str "https://example.test/";"title",str "Files"]]);
     "a started download without a UUID", moved (`List [obj ["id",str "../escape";"suggestedFilename",str "report.csv"]]);
     "a started download without its name", moved (`List [obj ["id",str "6f1c1d5e-2b0a-4c3e-9a51-0d2f6d1b7e40"]])];
  reply := (fun _ -> answered (obj ["error",str "page.goto failed: net::ERR_NAME_NOT_RESOLVED";
    "tab",obj ["url",str "https://example.test/";"title",str "Files"];"downloads",`List [obj ["id",str "../escape"]]]));
  (match goto () with
   | Error (Live.Outcome_unknown detail) ->
     check bool "a malformed list keeps the move's own failure" true (String_util.contains_substring detail "ERR_NAME_NOT_RESOLVED")
   | other -> failf "a failed move with a malformed list was %s" (failure_kind other));
  reply := (fun _ -> answered (obj ["label",str "p2";"error",str "page.goto failed: net::ERR_ABORTED";
    "tab",obj ["url",str "about:blank";"title",str "";"active",`Bool true];
    "downloads",`List [obj ["id",str "6f1c1d5e-2b0a-4c3e-9a51-0d2f6d1b7e40";"suggestedFilename",str "report.csv"]]]));
  (match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://example.test/report.csv";reach=Lane.Action.Anywhere})) with
  | Error (Live.Partial_failure {receipt; message; _}) ->
    check string "a new tab whose first address is a file names its download"
      {|[{"downloadId":"6f1c1d5e-2b0a-4c3e-9a51-0d2f6d1b7e40","suggestedFilename":"report.csv"}]|}
      (Yojson.Safe.to_string (field "downloads" receipt));
    check bool "and says not to open another" true (String_util.contains_substring message "Do not open another tab")
  | other -> failf "a new tab on a file was %s" (failure_kind other));
  reply := (fun _ -> answered (obj ["label",str "p3";"error",str "page.goto failed: net::ERR_ABORTED";"tab",`Null;
    "downloads",`List [obj ["id",str "6f1c1d5e-2b0a-4c3e-9a51-0d2f6d1b7e40";"suggestedFilename",str "report.csv"]]]));
  match dispatch peer Live.Page_act (act_args (Lane.Action.Open_tab {url="https://example.test/report.csv";reach=Lane.Action.Anywhere})) with
  | Error (Live.Partial_failure {message; _}) ->
    check bool "a new tab not listed afterwards gives no read to do" false (String_util.contains_substring message "read that tab's downloads");
    check bool "and says it was not listed" true (String_util.contains_substring message "not listed afterwards")
  | other -> failf "a new tab gone after a file was %s" (failure_kind other)

(* An upload hands the worker's copies to the native SDK and records the
   chosen metadata. The page reads the files later, so the copies outlive the
   upload's own scope and go only once the space has ended. *)
let test_an_upload_keeps_its_files_until_the_space_ends () =
  let directory = Unix.realpath (capture_directory ()) in
  let snapshot = match Lane.Upload_lease.prepare_files ~temp_dir:directory ~files:["note.txt",(fun () -> Ok "hello")] () with
    | Ok snapshot -> snapshot
    | Error (Lane.Upload_lease.Read_failed _ | Lane.Upload_lease.Snapshot_failed _) -> fail "the batch was not prepared" in
  let paths = Lane.Upload_lease.paths snapshot in
  let reply = ref (fun _ -> fail "no reply was set") and asked = ref [] in
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.upload" -> asked := sent.args :: !asked; !reply sent
    | "space.finish" -> answered (obj ["spaceId",`Int 51;"closedSpace",`Bool true;
        "keptManagedLabels",`List [];"closedManagedLabels",`List [];"preservedUnmanagedCount",`Int 0])
    | other -> failf "unexpected step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let upload ?(selector="#file") paths = dispatch peer Live.Page_act
      (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target=Lane.Action.File_input selector;paths}})) in
  let row = obj ["url",str "https://app.slack.com/";"title",str "Slack"] in
  reply := (fun _ -> answered (obj ["error",`Null;"dialog",`Null;"tab",row]));
  (match upload paths with
   | Ok receipt -> check string "the staged files handed to the SDK"
       {|{"inputReadiness":"command_settled","tabId":1,"action":"upload","chosen":[{"name":"note.txt","size":5}],"url":"https://app.slack.com/","title":"Slack"}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "the upload was %s" (failure_kind other));
  check (list string) "ego was given the copies" paths
    (List.map text (Yojson.Safe.Util.to_list (field "paths" (List.hd !asked))));
  check string "and the selector as given" "#file" (text (field "selector" (List.hd !asked)));
  Lane.Upload_lease.release snapshot;
  check bool "the copies outlive the upload's own scope" true (List.for_all Sys.file_exists paths);
  reply := (fun _ -> answered (obj ["error",`Null;"dialog",ego_dialog "alert" "uploaded";"tab",row]));
  (match upload paths with
   | Ok receipt -> check string "an upload that opened a dialog answers with it"
       {|{"inputReadiness":"command_settled","tabId":1,"action":"upload","chosen":[{"name":"note.txt","size":5}],"url":"https://app.slack.com/","title":"Slack","dialog":{"type":"alert","message":"uploaded"}}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "an upload that opened a dialog was %s" (failure_kind other));
  reply := (fun _ -> answered (obj ["error",str "Target closed";"dialog",`Null;"tab",row]));
  check string "a failed setInputFiles leaves the input unknown" "unknown" (failure_kind (upload paths));
  reply := (fun _ -> answered (obj ["error",str "SDK could not resolve the file input";"dialog",`Null;"tab",row]));
  check string "a native input failure is uncertain" "unknown" (failure_kind (upload ~selector:"#none" paths));
  let runs = List.length !asked in
  check bool "a missing file is refused" true
    (String_util.contains_substring (before_effect "a missing file" (upload [Filename.concat directory "absent.txt"])) "absent.txt");
  check bool "and so is no file" true
    (String_util.contains_substring (before_effect "no file" (upload [])) "at least one file");
  check int "neither runs ego" runs (List.length !asked);
  check (result unit string) "finish" (Ok ()) (Peer.finish peer);
  check bool "the space's end lets the copies go" false (List.exists Sys.file_exists paths)

(* A page that makes its file input on a click gets the copies through ego's
   file chooser. The click is the effect, so a chooser that did not open is
   reported after it; the receipt lists what was handed to the chooser, and
   the copies stay until the space ends, as for a file input. *)
let test_an_upload_through_a_file_chooser_answers_what_it_handed () =
  let directory = Unix.realpath (capture_directory ()) in
  let snapshot = match Lane.Upload_lease.prepare_files ~temp_dir:directory ~files:["note.txt",(fun () -> Ok "hello")] () with
    | Ok snapshot -> snapshot
    | Error (Lane.Upload_lease.Read_failed _ | Lane.Upload_lease.Snapshot_failed _) -> fail "the batch was not prepared" in
  let paths = Lane.Upload_lease.paths snapshot in
  let reply = ref (fun _ -> fail "no reply was set") and asked = ref [] in
  let peer = opened (fun sent -> match sent.step with
    | "tabs.list" -> answered tabs
    | "page.choose_files" -> asked := sent.args :: !asked; !reply sent
    | "space.finish" -> answered (obj ["spaceId",`Int 51;"closedSpace",`Bool true;
        "keptManagedLabels",`List [];"closedManagedLabels",`List [];"preservedUnmanagedCount",`Int 0])
    | other -> failf "unexpected step %s" other) in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let choose ?actor ?(opener="#attach") paths = dispatch ?actor peer Live.Page_act
      (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target=Lane.Action.Chooser_opener opener;paths}})) in
  let row = obj ["url",str "https://app.slack.com/";"title",str "Slack"] in
  let chose ?(error=`Null) ?(sdk=obj []) ?(thrown=`Null) ?(dialog=`Null) () =
    answered (obj ["error",error;"sdkAnswer",sdk;"thrown",thrown;"dialog",dialog;"tab",row]) in
  let last () = List.hd !asked in
  reply := (fun _ -> chose ());
  (match choose paths with
   | Ok receipt -> check string "the files handed to the chooser"
       {|{"inputReadiness":"command_settled","tabId":1,"action":"upload","chosen":[{"name":"note.txt","size":5}],"url":"https://app.slack.com/","title":"Slack"}|}
       (Yojson.Safe.to_string receipt)
   | other -> failf "the upload was %s" (failure_kind other));
  check (list string) "ego was given the copies" paths
    (List.map text (Yojson.Safe.Util.to_list (field "paths" (last ()))));
  check string "and the opener as given" "#attach" (text (field "opener" (last ())));
  check string "whose click is labelled" "MASC · agent · upload" (text (field "cursor" (last ())));
  ignore (choose ~actor:"keeper/fixture-peer" paths);
  check string "with the actor when there is one" "MASC · keeper/fixture-peer · upload" (text (field "cursor" (last ())));
  Lane.Upload_lease.release snapshot;
  check bool "the copies outlive the upload's own scope" true (List.for_all Sys.file_exists paths);
  reply := (fun _ -> chose ~dialog:(ego_dialog "alert" "uploaded") ());
  (match choose paths with
   | Ok receipt -> check bool "a dialog the files opened is in the receipt" true
       (String_util.contains_substring (Yojson.Safe.to_string receipt) {|"dialog":{"type":"alert","message":"uploaded"}|})
   | other -> failf "an upload that opened a dialog was %s" (failure_kind other));
  reply := (fun _ -> chose ~error:(str "the opener opened no file chooser: page.waitForFileChooser timed out after 5000ms") ());
  (match choose paths with
   | Error (Live.Outcome_unknown detail | Live.Observed_failure {disposition=Live.Uncertain;message=detail;_}) ->
     check bool "a chooser that did not open is reported after the click" true (String_util.contains_substring detail "opened no file chooser")
   | other -> failf "a click that opened no chooser was %s" (failure_kind other));
  let unclicked name word =
    reply := (fun _ -> chose ~error:(str "ego did not click the opener: native selector not found") ~sdk:`Null
      ~thrown:(obj ["name",str name;"kind",str "permanent"]) ());
    let result = choose ~opener:"#none" paths in
    check string (name ^ ": a native opener failure is uncertain") "unknown" (failure_kind result);
    check string (name ^ ": its word") word (reported_readiness peer result) in
  (* The SDK declares that it never found the opener, so nothing was pressed. *)
  unclicked "ElementResolutionError" "command_settled";
  unclicked "Error" "release_uncertain";
  let runs = List.length !asked in
  check bool "a missing file is refused" true
    (String_util.contains_substring (before_effect "a missing file" (choose [Filename.concat directory "absent.txt"])) "absent.txt");
  check int "without running ego" runs (List.length !asked);
  check (result unit string) "finish" (Ok ()) (Peer.finish peer);
  check bool "the space's end lets the copies go" false (List.exists Sys.file_exists paths)

(* The stand-in exposes only the SDK upload boundary. No DOM evaluator is
   available: selector resolution and file-input validation belong to Ego. *)
let upload_stand_in ~opens ~fails = Printf.sprintf {js|
const opens = %s;
let open = null;
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
const page = {
  info: async () => open === null ? {url: "https://example.test/", title: "Form", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600} : {dialog: open},
  setInputFiles: async (selector, paths) => {
    seen.push("set " + selector + " " + paths.length);
    if (%b) throw new Error("native selector not found");
    open = opens;
    return {};
  },
};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", openedBy: "agent", url: "https://example.test/", title: "Form", targetId: "T1", active: true}],
  page: () => page,
});
|js} (Yojson.Safe.to_string opens) fails

let test_the_upload_script_runs_in_node () =
  let directory = Unix.realpath (capture_directory ()) in
  let path = Filename.concat directory "note.txt" and other = Filename.concat directory "two.txt" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel "hello");
  Out_channel.with_open_bin other (fun channel -> Out_channel.output_string channel "second");
  let opens = ref `Null and fails = ref false and output = ref "" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Form" ~url:"https://example.test/" ~active:true ()])
    | "page.upload" -> output := in_node (upload_stand_in ~opens:!opens ~fails:!fails ^ script); Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
    | None -> fail "the stand-in did not say what it saw" in
  let upload ?(selector="#file") paths = dispatch peer Live.Page_act
      (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target=Lane.Action.File_input selector;paths}})) in
  (match upload [path] with
   | Ok receipt -> check string "the staged files handed to the SDK" {|[{"name":"note.txt","size":5}]|} (Yojson.Safe.to_string (field "chosen" receipt))
   | other -> failf "the upload was %s" (failure_kind other));
  check (list string) "one native call preserves the CSS selector" ["set #file 1"] (seen ());
  ignore (upload ~selector:"@file-ref" [path]);
  check (list string) "a snapshot ref reaches the SDK unchanged" ["set @file-ref 1"] (seen ());
  ignore (upload ~selector:"loc=label:Attachment" [path; other]);
  check (list string) "semantic locator and both paths reach the SDK unchanged"
    ["set loc=label:Attachment 2"] (seen ());
  fails := true;
  check string "a native selector failure is uncertain" "unknown" (failure_kind (upload ~selector:"#none" [path]));
  check (list string) "the failed native call is not retried" ["set #none 1"] (seen ());
  fails := false;
  opens := ego_dialog "alert" "too big";
  (match upload [path] with
   | Ok receipt -> check string "the dialog it opened" {|{"type":"alert","message":"too big"}|} (Yojson.Safe.to_string (field "dialog" receipt))
   | other -> failf "an upload that opened a dialog was %s" (failure_kind other));
  check (list string) "the dialog requires no DOM readback" ["set #file 1"] (seen ())

(* The chooser SDK stand-in has no DOM evaluator. Its native click
   opens a file chooser when [opens] holds, one that takes several files when
   [multiple] does; its setFiles answers [set], or throws when [fails] holds.
   Every entered setFiles disposes the chooser, including backend failure;
   setFiles([]) handles a captured chooser that was never filled. *)
let chooser_stand_in ~opens ~multiple ~set ~fails ~click_fails = Printf.sprintf {js|
const fs = await import("node:fs");
const nodePath = await import("node:path");
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
let waiting = null;
let activeChooser = false;
let clickFails = %b;
let setFails = %b;
let chooserHandled = false;
const chooser = {
  isMultiple: async () => %b,
  setFiles: async paths => {
    if (chooserHandled) { seen.push("duplicate set"); throw new Error("this file chooser was already handled"); }
    chooserHandled = true;
    activeChooser = false;
    if (paths.length === 0) { seen.push("closed"); return {}; }
    if (setFails) throw new Error("Node is not a file input element");
    seen.push("chosen " + paths.map(path => nodePath.basename(path) + "/" + fs.statSync(path).size).join(",")); return %s;
  },
};
const page = {
  info: async () => ({url: "https://example.test/", title: "Form", w: 800, h: 600, sx: 0, sy: 0, pw: 800, ph: 600}),
  waitForFileChooser: options => {
    if (activeChooser) throw new Error("this Page is already waiting for a file chooser");
    seen.push(options === undefined ? "wait native" : "wait custom"); return new Promise((resolve, reject) => { waiting = {resolve, reject}; });
  },
  click: async (selector, options) => {
    seen.push("click " + selector + " " + options.label);
    if (waiting !== null) { if (%b) { activeChooser = true; chooserHandled = false; waiting.resolve(chooser); } else waiting.reject(new Error("page.waitForFileChooser timed out after 5000ms")); }
    if (selector === "#none") throw new Error("native selector not found");
    if (clickFails) throw new Error("click response lost");
    return {};
  },
};
const taskSpace = async () => ({
  ownership: "agent",
  tabs: async () => [{label: "p1", openedBy: "agent", url: "https://example.test/", title: "Form", targetId: "T1", active: true}],
  page: () => page,
});
|js} click_fails fails multiple (Yojson.Safe.to_string set) opens

let test_the_chooser_script_runs_in_node () =
  let directory = Unix.realpath (capture_directory ()) in
  let path = Filename.concat directory "note.txt" and other = Filename.concat directory "two.txt" in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel "hello");
  Out_channel.with_open_bin other (fun channel -> Out_channel.output_string channel "second");
  let opens = ref true and multiple = ref false and set = ref (obj []) and fails = ref false
  and click_fails = ref false and output = ref "" in
  let run ~window_s script =
    let sent = sent_of ~window_s script in
    match sent.step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"Form" ~url:"https://example.test/" ~active:true ()])
    | "page.choose_files" ->
      let recovery = if !click_fails || !fails then
          "\nclickFails = false; setFails = false; const savedLog = console.log; console.log = () => {};\n{\n"
          ^ script ^ "\n}\nconsole.log = savedLog;\n"
        else "" in
      output := in_node (chooser_stand_in ~opens:!opens ~multiple:!multiple ~set:!set ~fails:!fails ~click_fails:!click_fails
        ^ "\n{\n" ^ script ^ "\n}\n" ^ recovery); Ok !output
    | other -> failf "unexpected step %s" other in
  let peer = match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
    | Ok peer -> peer | Error detail -> fail detail in
  ignore (dispatch peer Live.Tabs_list (obj []));
  let seen () = match List.find_opt (String.starts_with ~prefix:"seen ") (String.split_on_char '\n' !output) with
    | Some line -> Yojson.Safe.Util.(to_list (Yojson.Safe.from_string (after ~prefix:"seen " line)) |> List.map to_string)
    | None -> fail "the stand-in did not say what it saw" in
  let choose ?(opener="#attach") paths = dispatch peer Live.Page_act
      (act_args (Lane.Action.On_tab {tab_id=1;interaction=Lane.Action.Upload {target=Lane.Action.Chooser_opener opener;paths}})) in
  let unknown label result = match result with
    | Error (Live.Outcome_unknown detail | Live.Observed_failure {disposition=Live.Uncertain;message=detail;_}) -> detail
    | other -> failf "%s was %s" label (failure_kind other) in
  (match choose [path] with
   | Ok receipt ->
     check string "what the chooser was handed" {|[{"name":"note.txt","size":5}]|} (Yojson.Safe.to_string (field "chosen" receipt));
     check string "the click's own answer settles the input" "command_settled" (text (field "inputReadiness" receipt))
   | other -> failf "the upload was %s" (failure_kind other));
  check (list string) "armed with native wait, clicked with its label, then chosen"
    ["wait native";"click #attach MASC · agent · upload";"chosen note.txt/5"] (seen ());
  check bool "a chooser that takes one file gets none of two" true
    (String_util.contains_substring (unknown "two files" (choose [path; other])) "takes one file");
  check bool "and nothing was chosen" false (List.exists (String.starts_with ~prefix:"chosen") (seen ()));
  check bool "the chooser is closed so the next one can open" true (List.mem "closed" (seen ()));
  fails := true;
  check bool "a setFiles that fails is reported after the click" true
    (String_util.contains_substring (unknown "a failed setFiles" (choose [path])) "ego did not set the files");
  check bool "the SDK owns cleanup after setFiles was entered" false (List.mem "closed" (seen ()));
  check bool "no second setFiles is attempted on a handled chooser" false (List.mem "duplicate set" (seen ()));
  check bool "the next chooser succeeds after SDK-owned failure cleanup in the same process" true
    (List.mem "chosen note.txt/5" (seen ()));
  fails := false;
  click_fails := true;
  let lost = choose [path] in
  check bool "a click whose response fails retains its original outcome uncertainty" true
    (String_util.contains_substring (unknown "a failed click response" lost) "ego did not click the opener: click response lost");
  check string "and says that its release is not known" "release_uncertain" (reported_readiness peer lost);
  check bool "the chooser opened by that click is closed" true (List.mem "closed" (seen ()));
  check bool "the next chooser upload succeeds in the same process" true (List.mem "chosen note.txt/5" (seen ()));
  click_fails := false;
  multiple := true;
  ignore (choose [path; other]);
  check bool "a multiple chooser gets both" true (List.mem "chosen note.txt/5,two.txt/6" (seen ()));
  ignore (choose ~opener:"@attach-ref" [path]);
  check bool "a snapshot opener ref reaches the SDK unchanged" true
    (List.mem "click @attach-ref MASC · agent · upload" (seen ()));
  ignore (choose ~opener:"loc=label:Attach" [path]);
  check bool "a semantic opener reaches the SDK unchanged" true
    (List.mem "click loc=label:Attach MASC · agent · upload" (seen ()));
  check bool "a native opener failure remains uncertain" true
    (String_util.contains_substring (unknown "native selector failure" (choose ~opener:"#none" [path])) "native selector not found");
  check (list string) "the SDK failure is dispatched once and any opened chooser is closed"
    ["wait native";"click #none MASC · agent · upload";"closed"] (seen ());
  set := obj ["dialog",ego_dialog "alert" "too big"];
  (match choose [path] with
   | Ok receipt -> check string "the dialog the files opened" {|{"type":"alert","message":"too big"}|} (Yojson.Safe.to_string (field "dialog" receipt))
   | other -> failf "an upload that opened a dialog was %s" (failure_kind other));
  opens := false;
  check bool "a click that opens no chooser is reported after the click" true
    (String_util.contains_substring (unknown "no chooser" (choose [path])) "opened no file chooser")

let test_saved_fetch_survives_snapshot_failure_and_reaches_download_broker () =
  let module Broker=Masc.Browser_addon_downloads in
  let ok=function Ok value->value|Error detail->fail detail in
  let root=Unix.realpath (Filename.temp_dir ~perms:0o700 "masc-fetch-peer-" "") in
  Fun.protect ~finally:(fun ()->Fs_compat.remove_tree root) (fun ()->
    let broker=ok (Broker.create ~directory:root) in
    let preserved=ref [] and original=ref None in
    let has_original_pin path =
      let expected=Unix.stat path in
      Array.exists (fun name->
        (* Darwin's devfd path stat reports the devfd mount's device, not
           the underlying file's device. Inspect an opened descriptor and
           close this temporary probe before looking at another entry. *)
        match Unix.openfile (Filename.concat "/dev/fd" name)
            [Unix.O_RDONLY;O_NONBLOCK;O_CLOEXEC] 0 with
        | fd->Fun.protect ~finally:(fun ()->Unix.close fd) (fun ()->
            let actual=Unix.fstat fd in
            actual.Unix.st_dev=expected.st_dev && actual.st_ino=expected.st_ino)
        | exception Unix.Unix_error ((Unix.ENOENT|EBADF|EACCES|EINVAL|ENODEV|ENXIO),_,_)->false)
        (Sys.readdir "/dev/fd") in
    Fun.protect ~finally:(fun ()->
      check (result unit string) "abandon preserves files without confirmed backend teardown"
        (Error "download cleanup requires confirmed backend teardown") (Broker.abandon broker);
      Option.iter (fun path->check bool "abandon closes the broker's original source pin" false (has_original_pin path)) !original;
      List.iter (fun (path,bytes)->check string "abandon preserves fixture-owned binary files" bytes
        (In_channel.with_open_bin path In_channel.input_all)) !preserved) (fun ()->
      let downloads_directory=Broker.downloads_directory ~directory:root in
      Unix.mkdir downloads_directory 0o700;
      let download_root=Filename.concat downloads_directory "ego" in Unix.mkdir download_root 0o700;
      let capture=Filename.concat root "capture" in Unix.mkdir capture 0o700;
      let program=Filename.concat root "sdk-stand-in.cjs" in
      Out_channel.with_open_bin program (fun channel->output_string channel {js|
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto');
globalThis.crypto=crypto;
const ownedRoot=process.argv[2],bytes=Buffer.from([0,255,128,13,10,0,65]);
let fetchCalls=0,snapshots=0;
const page={
 url:async()=> 'https://fixture.test/start',title:async()=> 'Binary fixture',info:async()=>({dialog:null}),
 waitForEvent:()=>new Promise(()=>{}),
 evaluate:async()=>false,
 snapshot:async()=>{snapshots++;if(snapshots===1)throw Error('final snapshot response lost');return 'later snapshot';},
 fetch:async(url,options)=>{
  fetchCalls++;
  if(url!=='/binary'||options.credentials!=='include'||options.timeout!==37)throw Error('native fetch options lost');
  if(path.dirname(options.saveAs)!==ownedRoot||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(path.basename(options.saveAs)))
   throw Error('SDK write escaped fixture-owned UUID path');
  fs.writeFileSync(options.saveAs,bytes,{mode:0o600});
  return {ok:false,status:404,statusText:'Not Found',url:'https://fixture.test/binary',headers:{'content-type':'application/octet-stream'},savedPath:options.saveAs};
 }
};
globalThis.taskSpace=async reference=>{
 if(reference!==51&&reference!=='SDK Space')throw Error('unexpected Space');
 return {spaceId:51,name:'SDK Space',ownership:'agent',
  tabs:async()=>[{label:'p1',targetId:'T1',openedBy:'agent',title:'Binary fixture',url:'https://fixture.test/start',active:true}],
  page:label=>{if(label!=='p1')throw Error('wrong Page');return page;}};
};
const AsyncFunction=Object.getPrototypeOf(async function(){}).constructor;
(async()=>{
 for await(const line of require('node:readline').createInterface({input:process.stdin})){
  const request=JSON.parse(line);
  if(request.stats){process.stdout.write(JSON.stringify({fetchCalls,snapshots,sha256:crypto.createHash('sha256').update(bytes).digest('hex')})+'\n');continue;}
  const lines=[];
  try {await new AsyncFunction('console',request.script)({log:(...args)=>lines.push(args.join(' '))});
   process.stdout.write(JSON.stringify({output:lines.join('\n')+'\n'})+'\n');}
  catch(error){process.stdout.write(JSON.stringify({error:String(error)})+'\n');}
 }
})().catch(error=>{process.stderr.write(String(error));process.exitCode=1;});
|js});
      let channels=Unix.open_process_full
        ("node " ^ Filename.quote program ^ " " ^ Filename.quote download_root) (Unix.environment ()) in
      let incoming,outgoing,_errors=channels in
      Fun.protect ~finally:(fun ()->
        match Unix.close_process_full channels with
        | Unix.WEXITED 0 -> ()
        | WEXITED _|WSIGNALED _|WSTOPPED _ -> fail "persistent Node SDK stand-in did not close cleanly") (fun ()->
        let exchange value = output_string outgoing (Yojson.Safe.to_string value ^ "\n");flush outgoing;
          Yojson.Safe.from_string (input_line incoming) in
        let scripts=ref [] in
        let run ~window_s script =
          scripts:=(sent_of ~window_s script).step::!scripts;
          let reply=exchange (obj ["script",str script]) in
          match field "output" reply with
          | `String output -> Ok output
          | `Null|`Bool _|`Int _|`Intlit _|`Float _|`Assoc _|`List _ -> Error (Peer.Unobserved (Yojson.Safe.to_string reply)) in
        let published=ref [] in
        let downloads={Peer.root=download_root;publish=(fun path->published:=path::!published;Broker.publish broker path)} in
        let peer=ok (Peer.open_space ~downloads ~run ~run_native:(run ~window_s:0.) ~now
          ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"fixture" ~capture_directory:capture) in
        let served name=function Ok value->value
          | Error (Live.Before_effect detail|Outcome_unknown detail | Observed_failure {message=detail;_}|Partial_failure {message=detail;_})->failf "%s: %s" name detail in
        ignore (served "actual tabs listing" (dispatch peer Live.Tabs_list (obj [])));
        let arguments=obj ["tabId",`Int 1;"expectedUrl",str "https://fixture.test/start";"maxChars",`Int 100;
          "steps",`List [obj ["method",str "fetch";"url",str "/binary";
            "options",obj ["saveAs",str "binary report.bin";"credentials",str "include";"timeout",`Int 37]]]] in
        let partial=match Peer.dispatch ~command_id:"save-once-before-snapshot-failure" ~actor:"keeper/fetch-reader"
            peer ~verb:Live.Page_native_workflow arguments with
          | Error (Live.Partial_failure {tab_id=1;receipt;_})->receipt
          | other->failf "saved fetch with failed final snapshot was %s" (failure_kind other) in
        let completed=match field "completed" partial with
          | `List [row]->field "receipt" row | _->fail "completed save metadata was lost" in
        let download_id=text (field "downloadId" completed) in
        check string "completed workflow keeps fetch provenance" "fetch" (text (field "source" completed));
        check bool "workflow save receipt does not expose a source path" true (field "savedPath" completed=`Null);
        check int "HTTP error remains saved response data" 404 (Yojson.Safe.Util.to_int (field "status" completed));
        let listing=served "recover saved fetch" (dispatch peer Live.Page_downloads (obj ["tabId",`Int 1])) in
        let second=served "repeat download read" (dispatch peer Live.Page_downloads (obj ["tabId",`Int 1])) in
        check bool "repeated listing reuses the same private snapshot marker" true (listing=second);
        let row=match field "downloads" listing with `List [row]->row|_->fail "one saved fetch expected" in
        check string "the same completed fetch is recovered" download_id (text (field "downloadId" row));
        check string "download source is preserved" "fetch" (text (field "source" row));
        check string "requested filename remains artifact metadata" "binary report.bin" (text (field "suggestedFilename" row));
        check string "download is complete" "completed" (text (field "status" row));
        let saved=Filename.concat download_root download_id in
        check (list string) "the original file was published exactly once" [saved] !published;
        let bytes="\000\255\128\r\n\000A" in
        check string "SDK save kept binary bytes" bytes (In_channel.with_open_bin saved In_channel.input_all);
        original:=Some saved;preserved:=[saved,bytes];
        check bool "broker holds the original source until retirement" true (has_original_pin saved);
        let client=ok (Lane.client_id_of_string "00000000-0000-4000-8000-000000000001") in
        let other=ok (Lane.client_id_of_string "00000000-0000-4000-8000-000000000002") in
        let route=Lane.Live_route (Some client) and actor="keeper/fetch-reader" and verb=Lane.Page_downloads {tab_id=1} in
        let bound=ok (Broker.bind broker ~actor ~route ~verb listing) in
        let grant=match field "downloads" bound with
          | `List [row]->text (field "downloadGrant" (field "artifact" row))
          | _->fail "the actual broker did not bind the listing marker" in
        check bool "a different actor cannot claim the saved bytes" true
          (Result.is_error (Broker.claim broker ~id:grant ~actor:"keeper/foreign" ~route ~verb));
        check bool "another client cannot claim the saved bytes" true
          (Result.is_error (Broker.claim broker ~id:grant ~actor ~route:(Lane.Live_route (Some other)) ~verb));
        check bool "another tab read cannot claim the saved bytes" true
          (Result.is_error (Broker.claim broker ~id:grant ~actor ~route ~verb:(Lane.Page_downloads {tab_id=2})));
        let descriptor=match ok (Broker.claim broker ~id:grant ~actor ~route ~verb) with
          | Broker.Snapshot descriptor->descriptor | Published _->fail "first claim must hold a snapshot" in
        Fun.protect ~finally:(fun ()->ok (Broker.release broker ~id:grant ~actor ~route ~verb)) (fun ()->
          let snapshot_path=ok (Broker.snapshot_path ~directory:root ~snapshot_id:descriptor.snapshot_id) in
          preserved:=(snapshot_path,bytes)::!preserved;
          ok (Broker.snapshot_matches ~label:"saved fetch snapshot" ~path:snapshot_path descriptor (Unix.lstat snapshot_path));
          check int "descriptor counts binary bytes" (String.length bytes) descriptor.bytes;
          check string "broker snapshot preserves binary content" bytes (In_channel.with_open_bin snapshot_path In_channel.input_all);
          let stats=exchange (obj ["stats",`Bool true]) in
          check string "snapshot digest matches the saved binary" (text (field "sha256" stats))
            (Agent_core_sha256.to_hex descriptor.sha256);
          check int "listing never retries native fetch" 1 (Yojson.Safe.Util.to_int (field "fetchCalls" stats));
          check int "download recovery needs no new snapshot" 1 (Yojson.Safe.Util.to_int (field "snapshots" stats)));
        check (list string) "one persistent SDK session executes production wrappers without replay"
          ["space.open";"tabs.list";"page.native_workflow";"page.downloads";"page.downloads"] (List.rev !scripts))))

let suites =
  [ ( "downloads and uploads"
    , [ test_case "saved fetch survives snapshot failure and reaches the download broker" `Quick test_saved_fetch_survives_snapshot_failure_and_reaches_download_broker
      ; test_case "downloads are listed and published once" `Quick test_downloads_are_listed_and_published_once
      ; test_case "the download wait runs against a stand-in in node" `Quick test_the_download_wait_runs_in_node
      ; test_case "a move to a file's address reports the download it started" `Quick test_a_move_to_a_file_reports_the_download_it_started
      ; test_case "a step arms its download wait on the handle it acts through" `Quick test_a_step_arms_its_download_wait_on_the_handle_it_acts_through
      ; test_case "an upload keeps its files until the space ends" `Quick test_an_upload_keeps_its_files_until_the_space_ends
      ; test_case "the upload script runs against a stand-in in node" `Quick test_the_upload_script_runs_in_node
      ; test_case "an upload through a file chooser answers what it handed" `Quick test_an_upload_through_a_file_chooser_answers_what_it_handed
      ; test_case "the chooser script runs against a stand-in in node" `Quick test_the_chooser_script_runs_in_node
      ] )
  ]
