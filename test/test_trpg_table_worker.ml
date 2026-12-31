(* masc.trpg_table_worker: that the host takes each question it asks and brings
   an answer it reads, what it says of a write that may not have reached the
   disk, that nothing is written when the answer to it would not fit, and whose
   requests its screen answers, over a real socket too. What the table shows to
   the lane and on the screen as a round goes by. And that the worker's action
   form has a name for each choice of the package. *)

module W = Trpg_table_worker
module S = Mcp_protocol.Mcp_types
module T = Trpg_table
module Exact = Masc.Lane_addon_exact
module Json = Yojson.Safe

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let string = function `String text -> text | _ -> Alcotest.fail "not a text"
let check = Alcotest.(check string)

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let manifest = ok (W.Manifest.load ())
let site = ok (W.Site.load ())

(* The same package, as the host reads it. *)
let package = ok (Result.map_error Masc.Lane_addon_manifest.error_to_string
                    (Masc.Lane_addon_manifest.load ~path:"../addons/trpg-table/lane.toml"))

let with_folder run () =
  let folder = Filename.temp_dir "trpg-worker" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree folder) (fun () -> run folder)

let start ?fsync ?(max_reply_bytes = manifest.max_reply_bytes) ?(seed = Ok 7) folder =
  W.State.create ?fsync ~state:folder { manifest with max_reply_bytes } ~now:(fun () -> 1_800_000_000.) ~seed:(fun () -> seed)
    ~screen:(fun () -> W.Status.row (W.Status.Serving 19474) ~since:1_800_000_000.)

let log folder = Filename.concat folder "trpg-table/campaigns/1/log.jsonl"
let lines path = if Sys.file_exists path then In_channel.with_open_bin path In_channel.input_lines else []

let opening = [ "language", `String "ko"; "premise", `String "A lighthouse went dark."; "goal", `String "Light it again." ]

let act worker request_id action =
  let context = `Assoc [ "instance_id", `String "table"; "incarnation", `String "table-1" ] in
  W.State.answer worker "lane_act"
    (Some (`Assoc [ "context", context; "request_id", `String request_id; "action", `Assoc action ]))

let sitter seat : Json.t = `Assoc [ "seat", `String seat; "name", `String seat; "operator", `Bool false ]

let opens ?(more = []) ?(party = [ "kiri"; "bram" ]) worker request_id =
  act worker request_id
    ([ "kind", `String "open"; "party", `List (List.map sitter party) ] @ opening @ more)

let body (reply : S.tool_result) = Option.value reply.structured_content ~default:`Null
let status reply = string (get "status" (body reply))

(* -- What the host is asked. -- *)

let asked worker = match get "requests" (body (W.State.answer worker W.Tools.host_requests (Some (`Assoc [])))) with
  | `List requests -> requests
  | _ -> Alcotest.fail "the host is told what to ask"

(* The host reads the question, takes an answer that the package's schema and
   the question's own take, and brings it as it brings one of a patch walk. *)
let brings worker name output =
  let request = match List.find_opt (fun one -> get "output" one = `String name) (asked worker) with
    | Some request -> ok (Exact.request_of_json request)
    | None -> Alcotest.failf "%s is not asked for" name in
  let declared = match List.find_opt (fun (one : Masc.Lane_addon_types.exact_output) -> String.equal one.name name)
                         package.exact_outputs with
    | Some declared -> declared
    | None -> Alcotest.failf "the package declares no %s" name in
  let came = Exact.Answered {
      output = ok (Exact.validate_answer ~output:declared request output); usage = None;
      answered_by = Exact.Patch_walk { patch_id = "campaign"; walk_id = "player" } } in
  let reply = W.State.answer worker W.Tools.host_result
      (Some (`Assoc [ "request_id", `String request.request_id; "result", Exact.final_to_json (Exact.Call_final came) ])) in
  Alcotest.(check bool) (name ^ " is taken") true (get "accepted" (body reply) = `Bool true)

let scene : Json.t =
  let choice text ability : Json.t =
    `Assoc [ "text", `String text; "ability", `String ability; "dc", `Int 12; "gain", `Int 1; "hp_delta", `Int (-2);
             "danger", `Int 1 ] in
  `Assoc [ "narration", `String "The lamp is out."; "situation", `String "The door is shut.";
           "options", `List [ choice "Force the door." "str"; choice "Call out." "cha" ] ]

let takes number : Json.t = `Assoc [ "choice", `Int number; "how", `String "With the shoulder." ]

let picture : Json.t = Json.from_string
    {|{"shapes": [{"kind": "rect", "x": 1, "y": 1, "w": 9, "h": 9, "fill": "#102030"}]}|}

let story : Json.t = Json.from_string
    {|{"premise": "A ship ran aground below the light.", "goal": "Bring its crew ashore.", "ruleset": "basic",
       "difficulty": {"tracks": {"goal": 4, "danger": 4, "idle": 1}, "dc": {"low": 8, "high": 14},
                      "scene_hp": {"low": -4, "high": 0},
                      "option": {"gain": {"low": 1, "high": 2}, "danger": {"low": 1, "high": 2}}}}|}

let every_question folder =
  let worker = start folder in
  check "a campaign is open" "confirmed"
    (status (opens worker "first" ~party:[ "kiri"; "bram"; "ansel"; "wren" ]
               ~more:[ "pictures", `Bool true; "then", `String "next" ]));
  brings worker "narrate" scene;
  brings worker "draw" picture;
  List.iter (fun seat -> brings worker seat (takes 1)) [ "seat_1"; "seat_2"; "seat_3"; "seat_4" ];
  check "the campaign ends" "confirmed" (status (act worker "end" [ "kind", `String "end" ]));
  brings worker "next" story;
  brings worker "narrate" scene

(* -- A write that may not have reached the disk. -- *)

type fault = File | Folder

(* Fails the first sync of this kind after the log was written. *)
let failing fault =
  let written = ref false and failed = ref false in
  let fsync fd =
    let kind = (Unix.fstat fd).st_kind in
    if kind = Unix.S_REG then written := true;
    let target = match fault with File -> Unix.S_REG | Folder -> Unix.S_DIR in
    if !written && not !failed && kind = target then begin
      failed := true;
      raise (Unix.Unix_error (Unix.EIO, "fsync", ""))
    end;
    Unix.fsync fd in
  fsync, failed

let unsynced_action fault folder =
  let fsync, failed = failing fault in
  let worker = start ~fsync folder in
  check "nothing was begun" "failed_before_effect" (status (act worker "none" [ "kind", `String "open" ]));
  check "the outcome" "outcome_unknown" (status (opens worker "first"));
  Alcotest.(check bool) "the sync failed" true !failed;
  Alcotest.(check int) "the line is there" 1 (List.length (lines (log folder)));
  check "a table that starts again reads it" "confirmed" (status (act (start folder) "end" [ "kind", `String "end" ]))

(* No dice, no campaign. *)
let without_a_seed folder =
  let worker = start ~seed:(Error "no random number") folder in
  check "refused" "failed_before_effect" (status (opens worker "first"));
  Alcotest.(check (list string)) "nothing was written" [] (lines (log folder))

(* -- An answer that would not fit. -- *)

let too_long folder =
  let room = Lane_worker_reply.bytes (opens (start (Filename.concat folder "roomy")) "first") in
  let narrow = Filename.concat folder "narrow" in
  let worker = start ~max_reply_bytes:(room - 1) narrow in
  check "refused" "failed_before_effect" (status (opens worker "first"));
  Alcotest.(check (list string)) "nothing was written" [] (lines (log narrow))

(* -- An export. -- *)

(* The host keeps an artifact for good only when its package marks it. *)
let an_export_stays folder =
  let worker = start folder in
  check "a campaign is open" "confirmed" (status (opens worker "first"));
  let exported = body (act worker "export" [ "kind", `String "export" ]) in
  match get "artifacts" (get "output" exported) with
  | `List [ artifact ] ->
    check "the whole log" (String.concat "" (List.map (fun line -> line ^ "\n") (lines (log folder))))
      (Base64.decode_exn (string (get "data_base64" artifact)));
    Alcotest.(check bool) "marked to stay" true (get "preserve" artifact = `Bool true)
  | _ -> Alcotest.fail "an export hands over one artifact"

(* -- What the table shows. -- *)

let shown worker = match T.Flow.shown (W.State.flow worker) with
  | Ok shown -> shown
  | Error (`Log_error why | `Io_error why) -> Alcotest.fail why

let rows worker = let shown = shown worker in T.Rows.rows shown ~tallies:(T.Rows.tallies shown)
let in_lane lane rows = List.filter (fun row -> get "lane_id" row = `String lane) rows

let as_a_round_goes folder =
  let seed = 805_306_368_402_653 in
  let worker = start ~seed:(Ok seed) folder in
  check "a campaign is open" "confirmed" (status (opens worker "first"));
  (* Whom the table waits for, and whether the round is closed. *)
  let seen what waiting closed =
    let now = rows worker in
    let fields = match in_lane "trpg/table" now with
      | [ row ] -> get "fields" row
      | [] | _ :: _ -> Alcotest.failf "%s: the table has one row" what in
    let same = Alcotest.(check string) in
    let told value = Json.to_string value in
    same (what ^ ": waits for") (told (`List (List.map (fun seat -> `String seat) waiting))) (told (get "waiting_for" fields));
    same (what ^ ": the round") (told (`Bool closed)) (told (get "round_closed" fields));
    let table = Option.get (shown worker).current.table in
    let line = Printf.sprintf "  %s: %s" (T.Words.of_language table.opened.language).waiting_for (String.concat ", " waiting) in
    let on_screen = List.exists (fun one -> get "text" one = `String line) (T.Screen.lines (Some table)) in
    Alcotest.(check bool) (what ^ ": the screen says so") (waiting <> []) on_screen;
    now in
  brings worker "narrate" scene;
  let told = seen "a scene is told" [ "kiri"; "bram" ] false in
  let questions = asked worker in
  brings worker "seat_1" (takes 1);
  let declared = seen "a seat declared" [ "bram" ] false in
  brings worker "seat_2" (takes 2);
  let closed = seen "the round is closed" [] true in
  check "the campaign ends" "confirmed" (status (act worker "end" [ "kind", `String "end" ]));
  let over = seen "the campaign ended" [] true in
  Alcotest.(check (list int)) "how many rows each lane has" [ 1; 1; 2; 1; 1 ]
    (List.map (fun lane -> List.length (in_lane lane declared))
       [ "trpg/table"; "trpg/scene"; "trpg/characters"; "trpg/declarations"; "trpg/campaigns" ]);
  let changes lane before now = in_lane lane before <> in_lane lane now in
  let changed = Alcotest.(check bool) in
  changed "a declaration leaves the scene's row" false (changes "trpg/scene" told declared);
  changed "and changes the table's" true (changes "trpg/table" told declared);
  changed "a round leaves the campaign's row" false (changes "trpg/campaigns" told closed);
  changed "and the end changes it" true (changes "trpg/campaigns" closed over);
  (* Who plays could work out each roll from it. *)
  let holds text = match Str.search_forward (Str.regexp_string (string_of_int seed)) text 0 with
    | _ -> true
    | exception Not_found -> false in
  Alcotest.(check bool) "the log holds the seed" true (holds (List.hd (lines (log folder))));
  Alcotest.(check bool) "no question holds it" false (holds (Json.to_string (`List questions)));
  Alcotest.(check bool) "no row holds it" false (holds (Json.to_string (`List over)))

(* -- Whose requests the screen answers. -- *)

let port = 19474
let own = [ "Host", Printf.sprintf "127.0.0.1:%d" port ]

let answered ?(reads = true) frames target headers = match W.Web.step site frames ~port ~reads ~target headers with
  | W.Web.Answer { status; _ } -> status
  | W.Web.Follow after -> Alcotest.failf "%s follows after %d" target after

let who_is_answered folder =
  let frames = W.Frames.create (W.State.flow (start folder)) ~reader:"r" in
  let status = Alcotest.(check int) in
  let from site = ("Sec-Fetch-Site", site) :: own in
  status "a typed address" 200 (answered frames "/" own);
  status "the page itself" 200 (answered frames "/api/frames?after=0&limit=1" (from "same-origin"));
  status "another site's script" 403 (answered frames "/api/frames?after=0&limit=1" (from "cross-site"));
  let host name port = "Host", Printf.sprintf "%s:%d" name port in
  status "the other name of this address" 200 (answered frames "/" [ host "localhost" port ]);
  status "a page under the one name asking the other" 403
    (answered frames "/api/layout" [ host "localhost" port; "Origin", Printf.sprintf "http://127.0.0.1:%d" port ]);
  status "a name that leads here from outside" 403 (answered frames "/" [ host "table.example" port ]);
  status "another port" 403 (answered frames "/" [ host "127.0.0.1" (port + 1) ]);
  status "a name given twice" 403 (answered frames "/" (own @ own));
  status "a write" 405 (answered ~reads:false frames "/" own);
  status "a count with two texts" 400 (answered frames "/api/frames?after=00&limit=1" (from "same-origin"))

(* -- Over a socket. -- *)

let contains text part =
  let size = String.length part in
  let rec at start = start + size <= String.length text && (String.equal (String.sub text start size) part || at (start + 1)) in
  at 0

let over_a_socket folder =
  Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env and net = Eio.Stdenv.net env in
      Eio.Time.with_timeout_exn clock 30.0 (fun () ->
          Eio.Switch.run (fun sw ->
              let worker = start folder in
              let frames = W.Frames.create (W.State.flow worker) ~reader:"r" in
              let socket = Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
              let port = match Eio.Net.listening_addr socket with
                | `Tcp (_, port) -> port
                | `Unix _ -> Alcotest.fail "a loopback port" in
              Eio.Fiber.fork_daemon ~sw (fun () -> W.Web.serve site frames ~clock ~port socket);
              let ask ~sw meth path =
                let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
                Eio.Flow.copy_string (Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n" meth path port) flow;
                flow in
              Eio.Switch.run (fun sw ->
                  let flow = ask ~sw "GET" "/" in
                  Eio.Flow.copy_string "\r\n" flow;
                  let page = Eio.Flow.read_all flow in
                  Alcotest.(check bool) "the page" true
                    (String.starts_with ~prefix:"HTTP/1.1 200 " page && contains page "</html>"));
              (* What a refused request carries is not read as a request. *)
              Eio.Switch.run (fun sw ->
                  let inner = Printf.sprintf "GET / HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n\r\n" port in
                  let flow = ask ~sw "POST" "/" in
                  Eio.Flow.copy_string (Printf.sprintf "Content-Length: %d\r\n\r\n%s" (String.length inner) inner) flow;
                  let refused = Eio.Flow.read_all flow in
                  Alcotest.(check bool) "one answer, a refusal" true
                    (String.starts_with ~prefix:"HTTP/1.1 405 " refused && not (contains refused "</html>")));
              Eio.Switch.run (fun sw ->
                  let flow = ask ~sw "GET" "/api/live?after=0" in
                  Eio.Flow.copy_string "\r\n" flow;
                  let stream = Eio.Buf_read.of_flow ~max_size:4_194_304 flow in
                  let rec until prefix =
                    let line = Eio.Buf_read.line stream in
                    if String.starts_with ~prefix line then line else until prefix in
                  check "first the table" "event: table" (until "event: ");
                  let told = Json.from_string (Str.replace_first (Str.regexp_string "data: ") "" (until "data: ")) in
                  check "with no frame yet" "0" (Json.to_string (get "total" told));
                  check "the campaign opens" "confirmed" (status (opens worker "first"));
                  W.Frames.refresh frames;
                  (* A campaign that opened is another log: the page is told
                     its name and reads the frames. *)
                  check "another log by its name" "event: table" (until "event: ");
                  check "what follows is changed" "confirmed"
                    (status (act worker "second" [ "kind", `String "then"; "then", `String "next" ]));
                  W.Frames.refresh frames;
                  check "the frame comes by itself" "id: 2" (until "id: ")))))

(* A theme or a ruleset without a name there would keep the worker from starting. *)
let form_names_all () = ignore (ok (W.Tools.all manifest.package))

let () = Alcotest.run "trpg_table_worker" [
    "tools", [ Alcotest.test_case "the action form names each theme and ruleset" `Quick form_names_all ];
    "questions", [ Alcotest.test_case "each is one that the host takes" `Quick (with_folder every_question) ];
    "writes", [
      Alcotest.test_case "an action whose line did not sync" `Quick (with_folder (unsynced_action File));
      Alcotest.test_case "an action whose folder did not sync" `Quick (with_folder (unsynced_action Folder));
      Alcotest.test_case "a campaign without a seed" `Quick (with_folder without_a_seed);
      Alcotest.test_case "an answer that would not fit" `Quick (with_folder too_long);
      Alcotest.test_case "an export is marked to stay" `Quick (with_folder an_export_stays);
    ];
    "views", [ Alcotest.test_case "as a round goes by" `Quick (with_folder as_a_round_goes) ];
    "screen", [
      Alcotest.test_case "whose requests are answered" `Quick (with_folder who_is_answered);
      Alcotest.test_case "a page over a socket" `Quick (with_folder over_a_socket);
    ];
  ]
