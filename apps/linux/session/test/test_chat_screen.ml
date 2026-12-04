(* Chat_screen's rules, the same steps as the Swift app's ChatModel. *)

open Masc_desktop_chat
open Masc_desktop_session
module S = Chat_screen

let page ?(more = false) ?cursor ids : Keeper_chat_wire_t.keeper_chat_history_page =
  let row id = Printf.sprintf {|{"id":%S,"role":"assistant","content":"c","ts":1.0}|} id in
  Keeper_chat_wire_j.keeper_chat_history_page_of_string
    (Printf.sprintf {|{"schema":"masc.keeper_chat_history.page.v2","messages":[%s],"has_more":%b,"next_cursor":%s}|}
       (String.concat "," (List.map row ids))
       more
       (match cursor with Some cursor -> Printf.sprintf "%S" cursor | None -> "null"))

let text_frame delta =
  Keeper_chat_wire_j.frame_of_string
    (Printf.sprintf
       {|{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":%S,"metadata":{"masc":{"threadId":"keeper:imp","runId":"r","textResponse":{"content_generation":1,"stream_scope":1}}}}|}
       delta)

let record ?(body = {|{"request_id":"op-9","name":"imp","message":"saved one"}|}) request_id : Chat_operation.record =
  { keeper = "imp"; request_id; body; accepted = true }

let row_ids (t : S.t) = List.map (fun (row : Keeper_chat_wire_t.keeper_chat_history_row) -> row.id) t.rows
let live_text (t : S.t) = Option.map Live_reply.text t.live

let requests =
  Alcotest.testable
    (fun ppf requests ->
      Format.pp_print_list ~pp_sep:Format.pp_print_space
        (fun ppf -> function
          | S.Read_history {page_kind = Latest; _} -> Format.pp_print_string ppf "Read_history Latest"
          | S.Read_history {page_kind = After_end; _} -> Format.pp_print_string ppf "Read_history After_end"
          | S.Read_history {page_kind = Earlier cursor; _} -> Format.fprintf ppf "Read_history (Earlier %S)" cursor
          | Send { text } -> Format.fprintf ppf "Send %S" text
          | Run { record; after_sign_in; request = _ } -> Format.fprintf ppf "Run %s after_sign_in=%b" record.request_id (Option.is_some after_sign_in))
        ppf requests)
    (fun a b ->
      List.equal
        (fun x y ->
          match (x, y) with
          | S.Read_history a, S.Read_history b -> a = b
          | Send a, Send b -> a.text = b.text
          | Run a, Run b -> a.record = b.record && a.after_sign_in = b.after_sign_in
          | (Read_history _ | Send _ | Run _), _ -> false)
        a b)

let event request_id event = S.Event { request_id; event }
let read_of kind = function
  | [ S.Read_history read ] when read.page_kind = kind -> read
  | [] | [ (Read_history _ | Send _ | Run _) ] | _ :: _ :: _ -> Alcotest.fail "expected a single read of the requested page"

let history read page = S.History { read; page = Ok page }

let reload t =
  let t, _ = S.handle t (S.Started { request_id = "r"; text = "refresh" }) in
  let t, commands = S.handle t (event "r" Reload_history) in
  (t, read_of Latest commands)
let send t text = S.send (S.edit_draft t text)

let check_requests name expected (_, actual) = Alcotest.check requests name expected actual

let run_ids requests =
  List.filter_map
    (function
      | S.Run { record; after_sign_in = _; request = _ } -> Some record.request_id
      | Read_history _ | Send _ -> None)
    requests

let record_unreadable (t : S.t) =
  match t.notice with
  | Some (Record_unreadable _) -> true
  | Some (Read_failed _ | Not_saved _ | Store_failed _ | Token_refused | Interrupted _ | Ended _ | Run_stopped _) | None ->
    false

let idle (t : S.t) = match t.activity with S.Idle -> true | Saving _ | Running _ | Reloading_after_end -> false

(* Send, stream, end, and the page that holds the reply. *)
let one_message () =
  let t, first = S.create ~keeper:"imp" in
  let initial = read_of Latest first in
  let t, _ = S.handle t (history initial (page [ "a" ])) in
  check_requests "a blank message" [] (send t "  ");
  let t, sent = send t " hi " in
  Alcotest.check requests "sent trimmed" [ Send { text = "hi" } ] sent;
  Alcotest.(check string) "the entry empties" "" t.draft;
  check_requests "one at a time" [] (send t "again");
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  Alcotest.(check (option string)) "shows what was sent" (Some "hi") t.sent_text;
  let t, _ = S.handle t (event "op-1" (Show (text_frame "Hel"))) in
  let t, _ = S.handle t (event "op-1" (Show (text_frame "lo"))) in
  Alcotest.(check (option string)) "the live reply" (Some "Hello") (live_text t);
  let t, reload = S.handle t (event "op-1" (Ended Finished)) in
  let after_end = read_of After_end reload in
  Alcotest.(check (option string)) "the live reply stays until the page comes" (Some "Hello") (live_text t);
  let t, _ = S.handle t (history after_end (page [ "a"; "b" ])) in
  Alcotest.(check (option string)) "the page holds it now" None (live_text t);
  Alcotest.(check (option string)) "and the message" None t.sent_text;
  Alcotest.(check (list string)) "rows" [ "a"; "b" ] (row_ids t);
  Alcotest.(check bool) "idle" true (idle t)

let not_saved () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.resume t (record "op-9") in
  let t, next = S.handle t (Send_refused "disk full") in
  Alcotest.(check bool) "says so" true (t.notice = Some (Not_saved "disk full"));
  Alcotest.(check string) "the text is back in the entry" "hi" t.draft;
  Alcotest.(check (list string)) "the saved one runs" [ "op-9" ] (run_ids next);
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t = S.edit_draft t "typed anew" in
  let t, _ = S.handle t (Send_refused "disk full") in
  Alcotest.(check string) "a new draft stays" "typed anew" t.draft;
  Alcotest.(check bool) "idle again" true (idle t)

(* Enter while a message runs sends nothing and keeps the text. *)
let draft_waits () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, sent = send t "next" in
  Alcotest.check requests "not sent" [] sent;
  Alcotest.(check string) "kept" "next" t.draft

let interruption_then_frame () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, _ = S.handle t (event "op-1" (Interrupted Went_quiet)) in
  Alcotest.(check bool) "waiting to reconnect" true (t.notice = Some (Interrupted Went_quiet));
  let t, _ = S.handle t (event "op-1" (Show (text_frame "x"))) in
  Alcotest.(check bool) "a frame means it is back" true (t.notice = None);
  let t, _ = S.handle t (event "op-2" (Show (text_frame "late"))) in
  Alcotest.(check (option string)) "another run's frame is not drawn" (Some "x") (live_text t)

let ended_otherwise () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, commands = S.handle t (event "op-1" (Ended Not_sent)) in
  Alcotest.(check bool) "says how it ended" true (t.notice = Some (Ended Not_sent));
  let t, _ = S.handle t (S.History { read = read_of After_end commands; page = Error (Refused 403) }) in
  Alcotest.(check bool) "without the page the live reply stays" true (t.live <> None);
  Alcotest.(check bool) "idle" true (idle t)

(* Row 8 of D3: the token refusal keeps what was shown, and the resume after
   sign-in goes on from it. *)
let sign_in_and_resume () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, _ = S.handle t (event "op-1" (Show (text_frame "half"))) in
  let t, _ = S.handle t (event "op-1" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  Alcotest.(check bool) "sign in" true (t.notice = Some Token_refused);
  Alcotest.(check bool) "idle" true (idle t);
  let body = Stream_request.body (Stream_request.make ~keeper:"imp" ~request_id:"op-1" ~message:"hi") ~since_seq:None in
  let saved = record ~body "op-1" in
  let t, run = S.resume t saved in
  Alcotest.check requests "resumes with what it showed" [ Run { record = saved; request = Stream_request.make ~keeper:"imp" ~request_id:"op-1" ~message:"hi"; after_sign_in = Some (Replay_after_lookup Chat_operation.nothing_shown) } ] run;
  Alcotest.(check (option string)) "the live reply goes on" (Some "half") (live_text t);
  Alcotest.(check bool) "the refusal is old news" true (t.notice = None);
  check_requests "a record already running is ignored" [] (S.resume t saved)

let saved_wait_their_turn () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, waiting = S.resume t (record "op-9") in
  Alcotest.check requests "waits" [] waiting;
  check_requests "once" [] (S.resume t (record "op-9"));
  let t, commands = S.handle t (event "op-1" (Ended Finished)) in
  let after_end = read_of After_end commands in
  let t, next = S.handle t (history after_end (page [])) in
  Alcotest.(check (list string)) "runs after the page" [ "op-9" ] (run_ids next);
  Alcotest.(check (option string)) "shows the saved message" (Some "saved one") t.sent_text;
  Alcotest.(check (option string)) "a new live reply" (Some "") (live_text t)

let unreadable_record () =
  let t, _ = S.create ~keeper:"imp" in
  let t, run = S.resume t (record ~body:"{" "op-9") in
  Alcotest.check requests "not run" [] run;
  Alcotest.(check bool) "says so" true (record_unreadable t)

let run_stopped () =
  let t, _ = S.create ~keeper:"imp" in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, _ = S.resume t (record "op-9") in
  let t, next = S.handle t (Run_stopped { request_id = "op-1"; problem = "boom" }) in
  Alcotest.(check bool) "says so" true (t.notice = Some (Run_stopped "boom"));
  Alcotest.(check (list string)) "the saved one runs" [ "op-9" ] (run_ids next)

let earlier_pages () =
  let t, opened = S.create ~keeper:"imp" in
  let initial = read_of Latest opened in
  check_requests "no earlier page yet" [] (S.load_earlier t);
  let t, _ = S.handle t (history initial (page ~more:true ~cursor:"c1" [ "c"; "d" ])) in
  let t, earlier = S.load_earlier t in
  let earlier = read_of (Earlier "c1") earlier in
  check_requests "one at a time" [] (S.load_earlier t);
  Alcotest.(check bool) "the button waits" false (S.can_load_earlier t);
  let t, _ = S.handle t (history earlier (page [ "a"; "b" ])) in
  Alcotest.(check (list string)) "before the shown rows" [ "a"; "b"; "c"; "d" ] (row_ids t);
  Alcotest.(check bool) "no more" false t.has_more

(* An earlier page that comes after a newer latest page replaced the rows
   belongs to nothing shown. *)
let late_earlier_page () =
  let t, opened = S.create ~keeper:"imp" in
  let initial = read_of Latest opened in
  let t, _ = S.handle t (history initial (page ~more:true ~cursor:"c1" [ "c"; "d" ])) in
  let t, earlier = S.load_earlier t in
  let earlier = read_of (Earlier "c1") earlier in
  let t, refresh = reload t in
  let t, _ = S.handle t (history refresh (page ~more:true ~cursor:"c5" [ "x"; "y" ])) in
  let t, _ = S.handle t (history earlier (page [ "a"; "b" ])) in
  Alcotest.(check (list string)) "not put before rows it was not read for" [ "x"; "y" ] (row_ids t);
  Alcotest.(check bool) "the button is back" true (S.can_load_earlier t)

(* A sign-in refusal for an earlier page settles it only when it is the read
   the screen waits on. Refused after a newer latest page replaced the rows,
   it is not asked again and the button comes back for the new cursor;
   refused while still current, it is asked again after sign-in. *)
let refused_earlier_page () =
  let refused read =
    S.History { read; page = Error Masc_desktop_net.Server_reads.Token_refused } in
  let t, opened = S.create ~keeper:"imp" in
  let initial = read_of Latest opened in
  let t, _ = S.handle t (history initial (page ~more:true ~cursor:"c1" [ "c"; "d" ])) in
  let t, earlier = S.load_earlier t in
  let earlier = read_of (Earlier "c1") earlier in
  let current, retry = S.handle t (refused earlier) in
  Alcotest.check requests "waits for sign-in" [] retry;
  let _, retry = S.reconnect current in
  Alcotest.(check bool) "new connection reissues just the earlier read" true
    ((read_of (Earlier "c1") retry).id <> earlier.id);
  Alcotest.(check bool) "and the button still waits" false (S.can_load_earlier current);
  let t, refresh = reload t in
  let t, _ = S.handle t (history refresh (page ~more:true ~cursor:"c2" [ "x"; "y" ])) in
  let t, again = S.handle t (refused earlier) in
  Alcotest.check requests "the refused old read is not asked again" [] again;
  Alcotest.(check bool) "the button is back" true (S.can_load_earlier t);
  let t, next = S.load_earlier t in
  ignore (read_of (Earlier "c2") next);
  let t, late = S.handle t (refused earlier) in
  Alcotest.check requests "a second late refusal asks nothing" [] late;
  Alcotest.(check bool) "nor settles the new read" false (S.can_load_earlier t)

(* A latest page asked for before the end does not take the live reply's
   place; only the page read after the end does. *)
let late_latest_page () =
  let t, opened = S.create ~keeper:"imp" in
  let initial = read_of Latest opened in
  let t, _ = send t "hi" in
  let t, _ = S.handle t (Started { request_id = "op-1"; text = "hi" }) in
  let t, _ = S.handle t (event "op-1" (Show (text_frame "x"))) in
  let t, commands = S.handle t (event "op-1" (Ended Finished)) in
  let after_end = read_of After_end commands in
  let t, _ = S.handle t (history initial (page [ "a" ])) in
  Alcotest.(check (option string)) "the live reply stays" (Some "x") (live_text t);
  Alcotest.(check bool) "still waiting for the page after the end" false (idle t);
  let t, _ = S.handle t (history after_end (page [ "a"; "b" ])) in
  Alcotest.(check (option string)) "now it goes" None (live_text t);
  Alcotest.(check bool) "idle" true (idle t)

let () =
  Alcotest.run "chat_screen"
    [
      ( "rules",
        [
          Alcotest.test_case "one message" `Quick one_message;
          Alcotest.test_case "not saved" `Quick not_saved;
          Alcotest.test_case "the draft waits" `Quick draft_waits;
          Alcotest.test_case "interruption, then a frame" `Quick interruption_then_frame;
          Alcotest.test_case "ended otherwise" `Quick ended_otherwise;
          Alcotest.test_case "sign in and resume" `Quick sign_in_and_resume;
          Alcotest.test_case "saved ones wait" `Quick saved_wait_their_turn;
          Alcotest.test_case "unreadable record" `Quick unreadable_record;
          Alcotest.test_case "run stopped" `Quick run_stopped;
          Alcotest.test_case "earlier pages" `Quick earlier_pages;
          Alcotest.test_case "a late earlier page" `Quick late_earlier_page;
          Alcotest.test_case "a refused earlier page" `Quick refused_earlier_page;
          Alcotest.test_case "a late latest page" `Quick late_latest_page;
        ] );
    ]
