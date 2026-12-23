(* masc.trpg_table_worker: what it says of a write that may not have reached
   the disk, that nothing is written when the answer to it would not fit, and
   whose requests its screen answers, over a real socket too. And that the
   worker's action form has a name for each choice of the package. *)

module W = Trpg_table_worker
module S = Mcp_protocol.Mcp_types
module Json = Yojson.Safe

let get key value = match value with
  | `Assoc fields -> Option.value (List.assoc_opt key fields) ~default:`Null
  | _ -> Alcotest.failf "no object holds %s" key

let string = function `String text -> text | _ -> Alcotest.fail "not a text"
let check = Alcotest.(check string)

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let manifest = ok (W.Manifest.load ())
let site = ok (W.Site.load ())

let rec remove path =
  if Sys.is_directory path then begin
    Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path
  end else Sys.remove path

let with_folder run () =
  let folder = Filename.temp_dir "trpg-worker" "" in
  Fun.protect ~finally:(fun () -> remove folder) (fun () -> run folder)

let start ?fsync ?(max_reply_bytes = manifest.max_reply_bytes) folder =
  W.State.create ?fsync ~state:folder { manifest with max_reply_bytes } ~now:(fun () -> 1_800_000_000.) ~seed:(fun () -> 7)
    ~screen:(fun () -> W.Status.row (W.Status.Serving 19474) ~since:1_800_000_000.)

let log folder = Filename.concat folder "trpg-table/campaigns/1/log.jsonl"
let lines path = if Sys.file_exists path then In_channel.with_open_bin path In_channel.input_lines else []

let opening = [ "language", `String "ko"; "premise", `String "A lighthouse went dark."; "goal", `String "Light it again." ]

let act worker request_id action =
  let context = `Assoc [ "instance_id", `String "table"; "incarnation", `String "table-1" ] in
  W.State.answer worker "lane_act"
    (Some (`Assoc [ "context", context; "request_id", `String request_id; "action", `Assoc action ]))

let opens worker request_id = act worker request_id (("kind", `String "open") :: ("party", `List []) :: opening)

let calls worker tool arguments =
  W.State.answer worker "lane_call"
    (Some (`Assoc [ "tool", `String tool; "arguments", `Assoc arguments;
                    "caller", `Assoc [ "kind", `String "keeper"; "name", `String "gm" ] ]))

let body (reply : S.tool_result) = Option.value reply.structured_content ~default:`Null
let status reply = string (get "status" (body reply))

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

let disposition (reply : S.tool_result) = match Lane_addon_tool_result.failure reply with
  | _, disposition -> Tool_result.failure_effect_disposition_to_string disposition

let unsynced_call folder =
  let fsync, failed = failing File in
  let worker = start ~fsync folder in
  let same = Alcotest.(check string) in
  same "nothing was begun" (Tool_result.failure_effect_disposition_to_string Tool_result.Proven_pre_effect)
    (disposition (calls worker "trpg_resolve" [ "round", `Int 1 ]));
  same "the outcome" (Tool_result.failure_effect_disposition_to_string Tool_result.Effect_outcome_unknown)
    (disposition (calls worker "trpg_open" opening));
  Alcotest.(check bool) "the sync failed" true !failed

(* -- An answer that would not fit. -- *)

let too_long folder =
  let room = Lane_worker_reply.bytes (opens (start (Filename.concat folder "roomy")) "first") in
  let narrow = Filename.concat folder "narrow" in
  let worker = start ~max_reply_bytes:(room - 1) narrow in
  check "refused" "failed_before_effect" (status (opens worker "first"));
  Alcotest.(check (list string)) "nothing was written" [] (lines (log narrow))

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
    "writes", [
      Alcotest.test_case "an action whose line did not sync" `Quick (with_folder (unsynced_action File));
      Alcotest.test_case "an action whose folder did not sync" `Quick (with_folder (unsynced_action Folder));
      Alcotest.test_case "a Keeper's call whose line did not sync" `Quick (with_folder unsynced_call);
      Alcotest.test_case "an answer that would not fit" `Quick (with_folder too_long);
    ];
    "screen", [
      Alcotest.test_case "whose requests are answered" `Quick (with_folder who_is_answered);
      Alcotest.test_case "a page over a socket" `Quick (with_folder over_a_socket);
    ];
  ]
