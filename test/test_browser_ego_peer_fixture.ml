open Alcotest

module Peer = Masc.Browser_ego_peer
module Live = Masc.Browser_live_peer
module Lane = Browser_lane

let obj xs = `Assoc xs

let str s = `String s

(* What a script handed to the runner says about itself: the step on its
   first line, the arguments and the task space it opens. *)
type sent = { step : string; args : Yojson.Safe.t; space : Yojson.Safe.t; profile : Yojson.Safe.t option; window_s : float }

let after ~prefix line = String.sub line (String.length prefix) (String.length line - String.length prefix)

let sent_of ~window_s script =
  let lines = String.split_on_char '\n' script in
  let find prefix = match List.find_opt (String.starts_with ~prefix) (List.map String.trim lines) with
    | Some line -> after ~prefix line
    | None -> failf "the script has no line starting %S" prefix in
  let trailing text suffix =
    if String.ends_with ~suffix text then String.sub text 0 (String.length text - String.length suffix)
    else failf "%S does not end with %S" text suffix in
  let step=find "// masc-ego: " in
  let args=match Yojson.Safe.from_string (trailing (find "const args = JSON.parse(") ");") with
      | `String encoded -> Yojson.Safe.from_string encoded
      | _ -> failwith "the production args envelope must contain a JSON string" in
  (* taskSpace(reference) or taskSpace(reference, {profileId: ...}) *)
  let split_profile text =
    let marker = ", {profileId: " in
    let n = String.length marker in
    let rec at i = if i + n > String.length text then None
      else if String.sub text i n = marker then Some i else at (i + 1) in
    match at 0 with
    | None -> Yojson.Safe.from_string text, None
    | Some i -> Yojson.Safe.from_string (String.sub text 0 i),
        Some (Yojson.Safe.from_string (trailing (String.sub text (i + n) (String.length text - i - n)) "}")) in
  let space,profile = match step with
    | "space.status" | "space.profile" | "space.claim" -> Yojson.Safe.Util.member "spaceId" args, None
    | "space.named" -> Yojson.Safe.Util.member "name" args, None
    | "space.inspect" | "space.numbering" | "space.list" -> `Null, None
    | _ -> split_profile (trailing (find "task = await taskSpace(") ");") in
  { step;args;space;profile;window_s }

(* ego writes other lines too, such as its update notice; only the marked line is the answer. *)
let answered value = Ok ("[ego-browser:notice] an update is available\n" ^ Peer.result_marker
  ^ Yojson.Safe.to_string (obj ["ok",`Bool true;"value",value]) ^ "\n")

(* A refusal the script made before acting, and an error the frame caught. *)
let refused error = Ok (Peer.result_marker ^ Yojson.Safe.to_string (obj ["ok",`Bool false;"before",`Bool true;"error",str error]) ^ "\n")

let failed error = Ok (Peer.result_marker ^ Yojson.Safe.to_string (obj ["ok",`Bool false;"error",str error]) ^ "\n")

let field name json = Yojson.Safe.Util.member name json

let text json = Yojson.Safe.Util.to_string json

let contains text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0

(* Every directory a case made, removed with what is left in it once the run ends. *)
let created = ref []

let capture_directory () =
  let directory = Filename.temp_dir "masc-ego-peer-" "" in
  created := directory :: !created; directory

let () = at_exit (fun () -> List.iter (fun directory ->
  Array.iter (fun name -> Sys.remove (Filename.concat directory name)) (Sys.readdir directory);
  Sys.rmdir directory) !created)

(* Where the peer saves downloads when a case does not look at them; a
   publication there fails, as without a broker. *)
let no_downloads = {Peer.root = "/nonexistent/masc-ego-downloads"; publish = (fun _ -> Error "no download broker in this case")}

(* The peer's clock: a runner moves it to stand for the time a run took. *)
let clock = ref 0.

let now () = !clock

let opened ?(capture_directory=capture_directory ()) ?(downloads=no_downloads) run =
  let run ~window_s script = let sent = sent_of ~window_s script in
    if sent.step = "space.open" then answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"]) else run sent in
  match Peer.open_space ~downloads ~run ~run_native:(run ~window_s:0.) ~now ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory with
  | Ok peer -> peer
  | Error detail -> failf "the space did not open: %s" detail

(* Native inventory carries Page metadata without a Page.info read. *)
let tab_row ?origin ~label ~target ~title ~url ~active () =
  let origin=match origin,label with Some value,_ -> value | None,`Null -> "unknown" | None,_ -> "agent" in
  obj ["label",label;"targetId",str target;"openedBy",str origin;"title",str title;"url",str url;"active",`Bool active]

let tabs = `List [
  tab_row ~label:(str "p1") ~target:"T1" ~title:"Slack" ~url:"https://app.slack.com/" ~active:true ();
  tab_row ~label:`Null ~target:"T9" ~title:"Mail" ~url:"https://mail.example/" ~active:false ();
  tab_row ~label:(str "p2") ~target:"T2" ~title:"" ~url:"about:blank" ~active:false ()]

(* A JavaScript dialog as ego 0.6.0.16's page.info() names it. *)
let ego_dialog ?(default="") kind message = obj ["url",str "https://app.slack.com/";"frameId",str "F1";
  "message",str message;"type",str kind;"hasBrowserHandler",`Bool true;"defaultPrompt",str default]

(* What a page script answers from inside the page: its JSON text, or what it threw. *)
let in_page value = obj ["answer",str (Yojson.Safe.to_string value)]

let page_answer ~label value = answered (obj ["label",str label;"answer",in_page value])

let dispatch ?actor peer verb args = Peer.dispatch ?actor peer ~verb args

let before_effect name = function
  | Error (Live.Before_effect detail | Live.Observed_failure {disposition=Live.Not_started;message=detail;_}) -> detail
  | Ok _ -> failf "%s was served" name
  | Error (Live.Partial_failure _ | Live.Outcome_unknown _ | Live.Observed_failure {disposition=Live.Uncertain;_}) -> failf "%s failed after an effect" name

(* The number this connection gives the tab of a target, read by listing. *)
let tab_number peer target = match dispatch peer Live.Tabs_list (obj []) with
  | Error _ -> fail "the tabs were not listed"
  | Ok rows ->
    match List.find_opt (fun row -> field "targetId" (field "egoPage" row) = str target) (Yojson.Safe.Util.to_list rows) with
    | Some row -> Yojson.Safe.Util.to_int (field "id" row)
    | None -> failf "target %s is not listed" target

let act_args action = Yojson.Safe.Util.member "args" (Lane.verb_json (Lane.Page_act action))

let failure_kind = function
  | Ok _ -> "served"
  | Error (Live.Before_effect _ | Live.Observed_failure {disposition=Live.Not_started;_}) -> "before effect"
  | Error (Live.Partial_failure _) -> "partial"
  | Error (Live.Outcome_unknown _ | Live.Observed_failure {disposition=Live.Uncertain;_}) -> "unknown"

let viewport : Lane.Pointer.viewport = {document_id="d1"; width=800.; height=600.; scroll_x=0.; scroll_y=0.}

let observed_url = "https://app.slack.com/"

let interact_args ?(tab_id=1) action =
  Yojson.Safe.Util.member "args"
    (Lane.verb_json (Lane.Page_interact {tab_id;expected_url=Some observed_url;action}))

(* What the guard and the receipt scripts read: the page, its title and scroll. *)
let page_summary = in_page (obj ["url",str observed_url;"title",str "Slack";"scrollX",`Int 0;"scrollY",`Int 0])

(* What the DOM input script answers: the shared script's own answer. *)
let dom_answer value = answered (obj ["result",in_page value])

(* What a guarded input answers. [sdk] is what the SDK said of the press and its
   release, [`Null] when that call gave nothing. *)
let input_answer ?(error=`Null) ?(sdk=obj []) () =
  answered (obj ["guard",page_summary;"receipt",page_summary;"error",error;"sdkAnswer",sdk])

(* The pointer target script's answer: the URL, a point and the viewport it is in. *)
let resolved = in_page (obj ["url",str observed_url;"point",Lane.Pointer.point_to_json {x=0.25;y=0.5};
  "viewport",Lane.Pointer.viewport_to_json viewport])

let to_int = Yojson.Safe.Util.to_int

(* The readiness [with_session_state] stamps on what leaves the peer. *)
let reported_readiness peer result = match Peer.with_session_state peer ~sdk_process_started_at:None result with
  | Ok receipt | Error (Live.Observed_failure {receipt;_}|Live.Partial_failure {receipt;_}) -> text (field "inputReadiness" receipt)
  | Error (Live.Before_effect _|Live.Outcome_unknown _) -> fail "with_session_state left a failure without its receipt"

(* A cookie write goes into the operator's ego profile. The receipt is
   rebuilt from what the browser holds for the asked name and path on the
   page's host, never carries a value, and says the change outlives the SDK
   process. *)
let cookie_answer ?(name="session") ?(path="/") ?(domain="app.example.com") ?(extra=[]) () =
  obj (["name",str name;"domain",str domain;"path",str path;"secure",`Bool true;"httpOnly",`Bool true;
        "sameSite",str "Lax";"session",`Bool false;"expiry",`Int 1794043123;"replaced",`Bool false] @ extra)

(* A page.cookies answer: the cookies, their total and the page's storage
   names, as storage_names_script emits them. *)
let storage_answer ?(cookies=[]) ?total ?(local=obj ["count",`Int 1;"keys",`List [str "theme"];"truncated",`Bool false]) () =
  obj ["cookies",`List cookies;"total",`Int (Option.value total ~default:(List.length cookies));
       "storage",obj ["origin",str "https://app.slack.com";"localStorage",local;
                      "sessionStorage",obj ["error",str "SecurityError"];"indexedDb",obj ["unsupported",`Bool true]]]

(* A page.network answer as mascNetworkLog emits it, with one row of each state. *)
let network_row ?(url="http://127.0.0.1:18775/x?tag=REDACTED&token=REDACTED") ?(cut=false) ?(state=["state",str "pending"]) () =
  obj (["method",str "GET";"url",str url;"urlCut",`Bool cut;"timestamp",`Int 1794029599447;
        "requestHeaders",obj ["names",`List [str "X-Masc-L8";str "Referer"];"total",`Int 2]] @ state)

let network_answer ?(rows=[network_row ()]) ?(malformed=obj ["count",`Int 0;"last",`Null]) () =
  obj ["requests",`List rows;"dropped",`Int 0;"malformedEvents",malformed;"fullBufferReads",`Int 0]

(* A page.console answer as mascConsoleRead emits it. *)
let console_entry ?(kind="console") ?(level="log") ?(text="load-line 7 Object") ?(cut=false) () =
  obj ["type",str kind;"level",str level;"text",str text;"textCut",`Bool cut;"timestamp",`Int 1794035766700]

let console_answer ?(entries=[console_entry ()]) ?(hiding=obj ["offMs",`Int 8;"restored",`Bool true]) () =
  obj ["entries",`List entries;"dropped",`Int 0;"malformedEvents",obj ["count",`Int 0;"last",`Null];"hiding",hiding]

let png = "\137PNG\r\n\026\nfixture"

let state ~url ~width = in_page (obj ["url",str url;"title",str "Slack";
  "viewport",obj ["width",`Int width;"height",`Int 600]])

let in_node script =
  let directory = capture_directory () in
  let file = Filename.concat directory "step.mjs" and out = Filename.concat directory "out.txt" in
  Out_channel.with_open_bin file (fun channel -> Out_channel.output_string channel script);
  let fd = Unix.openfile out [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o600 in
  let pid = Unix.create_process "node" [|"node";file|] Unix.stdin fd Unix.stderr in
  Unix.close fd;
  match Unix.waitpid [] pid with
  | _, Unix.WEXITED 0 -> In_channel.with_open_bin out In_channel.input_all
  | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> fail "node did not run the step"

(* A stand-in for ego's hand-off: a space whose owner the case sets, and
   handOff, takeOverTaskSpace and the space's tab list that record each call. *)
let control_stand_in ~ownership ~user_page = Printf.sprintf {js|
const seen = [];
process.on("exit", () => console.log("seen " + JSON.stringify(seen)));
const taskSpace = async space => ({
  spaceId: space,
  name: "MASC login",
  ownership: %s,
  tabs: async () => { seen.push("tabs"); return [{label: "p1", targetId: "T1", openedBy: "agent", url: "https://app.slack.com/", title: "Slack", active: true}]; },
  page: () => ({info: async () => ({url: "https://app.slack.com/"})}),
  handOff: async () => { seen.push("handOff"); },
});
const takeOverTaskSpace = async id => { seen.push("takeOver " + id); return {
 spaceId:id,name:"MASC login",ownership:"agent",userPage:()=>%s,
 tabs:async()=>{seen.push("tabs");return [
  {label:"p2",targetId:"T2",openedBy:"agent",active:false},
  {label:null,targetId:"TU",openedBy:"unknown",active:false},
  {label:"p1",targetId:"T1",openedBy:"agent",active:true}];}}; };
|js} (Yojson.Safe.to_string (str ownership)) user_page

(* A peer whose [step] scripts run in node against [space], as much of ego's
   SDK as the script uses. *)
let peer_in_node ~step ~space =
  let run ~window_s script = match (sent_of ~window_s script).step with
    | "space.open" -> answered (obj ["spaceId",`Int 51;"name",str "SDK Space";"ownership",str "agent"])
    | "tabs.list" -> answered (`List [tab_row ~label:(str "p1") ~target:"T1" ~title:"A" ~url:"https://a.test/" ~active:true ()])
    | asked when String.equal asked step -> Ok (in_node (!space ^ script))
    | other -> failf "unexpected step %s" other in
  match Peer.open_space ~downloads:no_downloads ~run ~run_native:(run ~window_s:0.) ~now
      ~admission:(Browser_configuration.Agent_space 51) ~browser:Browser_lane.Ego_lite ~version:"0.6.0.16" ~capture_directory:(capture_directory ()) with
  | Ok peer -> ignore (dispatch peer Live.Tabs_list (obj [])); peer
  | Error detail -> fail detail
