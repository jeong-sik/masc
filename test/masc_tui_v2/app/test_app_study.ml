open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_app

let frame = 4 * 1024 * 1024
let study : Wire_lane_addons.study =
  { instance_id = "reader"; questions_lane = "book/questions"; sessions_lane = "book/rounds";
    measures_lane = "book/totals"; review_lane = "book/review" }
let target : Wire_study.target =
  { declaration_id = "course"; ask_id = "answer"; title = "Course"; study }
let query = Wire_study.Snapshot target
let lookup = Wire_study.Resolve { declaration_id = target.declaration_id; ask_id = target.ask_id }
let address =
  `Assoc ["declaration_id", `String target.declaration_id; "ask_id", `String target.ask_id;
          "resolution", `Assoc ["state", `String "answered"];
          "study", `Assoc ["instance_id", `String study.instance_id;
            "questions_lane", `String study.questions_lane; "sessions_lane", `String study.sessions_lane;
            "review_lane", `String study.review_lane; "measures_lane", `String study.measures_lane]]

let row lane fields =
  `Assoc ["lane_id", `String lane; "observed_at", `Int 2; "fields", `Assoc fields]

let fraction n d = `Assoc ["n", `Int n; "d", `Int d]

let totals =
  ["score", fraction 1 2; "participation", fraction 2 2; "recovery", fraction 0 1]

let snapshot ?(owner = target.declaration_id) ?(stopping = false) ?revision () =
  let instance =
    `Assoc ["instance_id", `String study.instance_id; "runtime_presence", `String "live";
            "stopping", `Bool stopping; "configuration", `Assoc ["id", `String owner];
            "package", `Assoc ["resources", `Assoc ["max_reply_bytes", `Int frame]]] in
  let fields = match revision with
    | None -> totals
    | Some id -> ("study_pages", `Assoc ["revision", `String id]) :: totals in
  let score = row (study.instance_id ^ "/" ^ study.measures_lane) fields in
  `Assoc ["instances", `List [instance]; "rows", `List [score]]

let record ?(totals = totals) quote =
  let session = "session_id", `String "s" in
  let card =
    ["topic", `String "Wiki"; "item_id", `String "note";
     "question", `Assoc ["prompt", `String "Who wrote it?"; "choices", `List []];
     "response", `Assoc ["kind", `String "wrote"; "text", `String "I did."];
     "key", `Assoc ["kind", `String "rubric"; "points", `List [`String "Name the owner"]];
     "judgments", `List []] in
  let source = `Assoc ["source_id", `String "wiki"; "pin", `String "wiki@2"; "quote", `String quote] in
  Yojson.Safe.to_string (`List [
    row study.sessions_lane [session];
    row study.questions_lane ([session; "ask_id", `String target.ask_id; "verdict", `String "incorrect";
                              "sources", `List []] @ card);
    row study.review_lane (["latest", `String "incorrect"; "sources", `List [source]] @ card);
    row study.measures_lane totals])

let get query reply = "GET", Wire_study.path query, None, (fun () -> 200, reply)

let post revision offset respond =
  let args = `Assoc ["kind", `String "study_page"; "ask_id", `String target.ask_id;
                    "revision", `String revision; "offset", `Int offset] in
  let body = `Assoc ["instance_id", `String study.instance_id; "expected_incarnation", `String study.instance_id;
                    "mode", `String "invoke"; "arguments", args] in
  "POST", "/api/v1/lane-addons/operator", Some body, respond

let page revision data offset until () =
  let chunk = String.sub data offset (until - offset) in
  200, `Assoc ["kind", `String "study_page"; "ask_id", `String target.ask_id;
               "revision", `String revision; "offset", `Int offset; "bytes", `Int (String.length data);
               "data_base64", `String (Base64.encode_string chunk);
               "io.github.jeong-sik/masc.observation-effect", `String "reads_only"]

let reads commands =
  List.filter_map (function
    | Cmd.Http_get { epoch; req = Cmd.Get_study request } -> Some (epoch, request)
    | Cmd.Http_post _ -> Alcotest.fail "a study retry must never resubmit an answer"
    | _ -> None) commands

let with_study run =
  let pending = Queue.create () in
  let exchange ~meth ~path ~request_body =
    match Queue.take_opt pending with
    | None -> Alcotest.failf "unexpected request %s %s" meth path
    | Some (expected_method, expected_path, expected_body, reply) ->
        Alcotest.(check string) "study method" expected_method meth;
        Alcotest.(check string) "study path" expected_path path;
        let body = match request_body with
          | "" -> None
          | bytes -> Some (Yojson.Safe.from_string bytes) in
        Alcotest.(check bool) "original incarnation, question, revision and offset" true
          (Option.equal Yojson.Safe.equal expected_body body);
        Some (reply ()) in
  Test_app_fixture.with_loopback_exchange ~exchange @@ fun _clock _bus exec ->
  let read exchanges (model, commands) =
    let epoch, request = match reads commands with
      | [read] -> read
      | _ -> Alcotest.fail "expected one study read" in
    List.iter (fun exchange -> Queue.add exchange pending) exchanges;
    let req = Cmd.Get_study request in
    let now = Clock.Mono.now () in
    let msg = Cmd_read_answer.answer exec ~epoch ~path:(Cmd.get_request_path req) ~requested_at:now
        ~show:(fun _ -> Alcotest.fail "exposed a partial study") req in
    Alcotest.(check bool) "the read walked the requested pages" true (Queue.is_empty pending);
    match msg with
    | Msg.Http_reply { epoch = original; reply = Msg.Reply_study { generation; result } }
      when Epoch.equal original epoch && generation = request.generation ->
        result, Update.step ~now model msg
    | _ -> Alcotest.fail "the study lost its original read identity" in
  run exec read

let open_study () = Study_window.show query (Model.initial ~auth_session:Rbac.admin_session ())

let retry_large_study () =
  let quote = "한글" ^ String.make frame 'x' ^ "끝" in
  let data = record quote in
  (* The first page stops inside the Korean citation. A stale read has
     already received that prefix when the worker publishes a new grade. *)
  let split = String.index data "한".[0] + 1 in
  let middle = split + frame / 2 in
  with_study @@ fun _exec read ->
  let result, (failed, effects) = read [
    get query (snapshot ~revision:"old" ());
    post "old" 0 (page "old" data 0 split);
    post "old" split (fun () -> 200, `Assoc ["kind", `String "study_changed"])
  ] (open_study ()) in
  Alcotest.(check bool) "a changed record gives no partial totals or automatic loop" true
    (Result.is_error result && reads effects = []
     && match failed.runtime.study_session.page with Failed _ -> true | _ -> false);
  let retry = Update.step ~now:(Clock.Mono.now ()) failed
      (Msg.Key_event { key = Keymap.Input.Char "r"; mods = Keymap.Input.no_mods }) in
  let _, reconnected = read [get lookup address] retry in
  let _, (shown, effects) = read [
    get query (snapshot ~revision:"new" ());
    post "new" 0 (page "new" data 0 split);
    post "new" split (page "new" data split middle);
    post "new" middle (page "new" data middle (String.length data))
  ] reconnected in
  Alcotest.(check bool) "a completed read does not poll again" true (reads effects = []);
  match shown.runtime.study_session.page with
  | Grades { round = [{ response = Some ["I did."]; _ }];
             review = [{ sources = [{ quote = received; _ }]; _ }];
             measures = Some { score = { n = 1; d = 2 }; _ } } ->
      Alcotest.(check bool) "reassembled the entire citation from the new revision" true
        (String.equal received quote)
  | _ -> Alcotest.fail "the fresh revision lost the answer, the review or the score"

let read_boundaries () =
  let data = record "citation" and revision = "live" in
  let initial = get query (snapshot ~revision ()) in
  let first = post revision 0 (page revision data 0 1) in
  with_study @@ fun exec read ->
  (match read [get query (snapshot ())] (open_study ()) with
   | Ok (Results { measures = Some _; _ }), _ -> ()
   | _ -> Alcotest.fail "a small observation should complete with its GET");
  let stopped (model : Model.t) effects =
    reads effects = []
    && match model.runtime.study_session with
       | { read = Idle; page = Failed _; _ } -> true
       | _ -> false in
  let fails exchanges =
    let result, (model, effects) = read exchanges (open_study ()) in
    Alcotest.(check bool) "no result or follow-up after a failed or interrupted page" true
      (Result.is_error result && stopped model effects) in
  fails [get query (snapshot ~owner:"other" ~revision ())];
  fails [get query (snapshot ~stopping:true ~revision ())];
  let one_page bytes = [initial; post revision 0 (page revision bytes 0 (String.length bytes))] in
  (match read (one_page data) (open_study ()) with
   | Ok (Results { measures = Some { recovery = { n = 0; d = 1 }; _ }; _ }), _ -> ()
   | _ -> Alcotest.fail "a matching page should publish the advertised counts");
  (* 0/1 and 0/2 show the same percentage but describe different attempts. *)
  let changed = ("recovery", fraction 0 2) :: List.remove_assoc "recovery" totals in
  fails (one_page (record ~totals:changed "citation"));
  let denied, (model, effects) =
    read [initial; first; post revision 1 (fun () -> 403, `Assoc [])] (open_study ()) in
  Alcotest.(check bool) "a denied page keeps its HTTP status" true
    (match denied with Error (Msg.Http_error { status = 403; _ }) -> true | _ -> false);
  Alcotest.(check bool) "losing access mid-read discards the result and stops requests" true
    (stopped model effects);
  fails [initial; post revision 0 (fun () ->
    Cmd_executor.execute exec (Cmd.Set_bearer_token (Some "test-account"));
    page revision data 0 1 ())];
  let guard instance_id =
    Cmd_executor.execute exec (Cmd.Update_workspace_guard { instance_id; workspace_sha256 = None }) in
  fails [initial; first; post revision 1 (fun () ->
    guard (Some "other-server");
    page revision data 1 (String.length data) ())];
  guard None;
  fails [initial; first; post revision 1 (fun () ->
    Cmd_executor.execute exec (Cmd.Sync_streams { epoch = Epoch.next Epoch.initial; streams = [] });
    page revision data 1 (String.length data) ())]

let suites =
  ["study", [
     Alcotest.test_case "retry a study larger than one worker reply" `Quick retry_large_study;
     Alcotest.test_case "stop on a changed worker, access or account" `Quick read_boundaries]]
