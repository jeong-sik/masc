open Masc
module S = Keeper_fork_store
module R = Keeper_fork_report
module L = Keeper_turn_log
module J = Yojson.Safe.Util

let ok = function Ok x -> x | Error e -> Alcotest.fail (S.describe e)
let check message value = Alcotest.(check bool) message true value
let keeper = "editor"
let trace = "private-trace"

let submit ?(parent="first") ?(lifetime=trace) db call =
  let input : Keeper_fork.input =
    { keeper; trace=lifetime; parent; task=None; basis=None; persona="private-persona"
    ; subject="private-subject"; context="private-context"; route="private-route"
    ; source=Thought {turn=parent;call;resource=None;channel=None} } in
  match ok (S.submit db ~now:1. input) with
  | Created r -> r
  | Existing _ -> Alcotest.fail "expected a new fork"
;;

let opening ?(overflow=false) ~trace ~turn fork receipt =
  let baseline : L.mark =
    { trace; closed_messages=1; session="private-session"; history_bytes=0;
      internal_bytes=0; chat_bytes=0; external_rows=0 } in
  let turn_ref = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:turn in
  L.Opened { at=10.; turn_ref; baseline; task=No_task; runtime="private-model";
             stimuli=[Fork {fork;receipt}] }
  |> Keeper_turn_log_codec.to_json
  |> (fun row ->
    if not overflow then row
    else `Assoc (("at",`Intlit "1e999") :: List.remove_assoc "at" (J.to_assoc row)))
  |> Yojson.Safe.to_string
;;

let with_directory run () =
  let directory = Filename.temp_dir "keeper-fork-" ".read" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree directory)
    (fun () -> run directory (ok (S.open_store ~directory)))
;;

let report ?(view=R.Recent) ?before ?(limit=1) ?(current=Some trace) directory =
  let path = Filename.concat directory "openings" in
  ok (R.dashboard ~directory ~keeper ~before ~limit
        ~view ~trace:current ~evidence:(fun () -> Keeper_fork_observation.evidence path)
        ~now:(fun () -> 12.))
;;

let only body = match J.member "rows" body with
  | `List [row] -> row
  | _ -> Alcotest.fail "one row expected"
;;

let rec sanitized receipt = function
  | `List xs -> List.for_all (sanitized receipt) xs
  | `Assoc xs -> List.for_all (fun (_,x) -> sanitized receipt x) xs
  | `String s -> not (String.equal s receipt || String.starts_with ~prefix:"private-" s)
  | _ -> true
;;

let parent_history directory db =
  let lifetime = "run-a" and parent = "run-a#1" in
  let a = submit ~lifetime ~parent db "private-a" in
  let running = ok (S.claim db ~keeper ~trace:lifetime ~now:2.) |> Option.get in
  let settled = ok (S.change db ~now:4. running (Propose
    {text="private-result";runtime="private-runtime";input_tokens=Some 100;output_tokens=Some 10})) in
  let receipt = Option.get (S.receipt settled) in
  ignore (ok (S.change db ~now:5. settled (Acknowledge receipt)));
  let read ?before () =
    let path = Filename.concat directory "openings" in
    ok (R.for_parent ~directory ~keeper ~trace:lifetime ~parent ~before ~limit:1
      ~evidence:(fun () -> Keeper_fork_observation.evidence path))
  in
  let first = only (read ()) in
  check "queue receipt alone is not an intake" (J.member "joined_at" first = `Float 5.
    && J.member "first_opening" first = `Null);
  let b = submit ~lifetime ~parent db "private-b" in
  ignore (submit ~lifetime ~parent:"run-a#2" db "private-other");
  ignore (submit ~lifetime:"run-b" ~parent:"run-b#1" db "private-next");
  let line = opening ~trace:lifetime ~turn:7 a.id receipt in
  Out_channel.with_open_bin (Filename.concat directory "openings") (fun oc ->
    output_string oc (String.concat "\n"
      [ opening ~trace:"run-b" ~turn:3 a.id receipt; opening ~trace:lifetime ~turn:4 b.id receipt
      ; opening ~trace:lifetime ~turn:5 a.id "private-other-receipt"
      ; line; line; opening ~trace:lifetime ~turn:9 a.id receipt; "" ]));
  let newest = read () in
  let before = Int64.of_string (J.member "next_before" newest |> J.to_string) in
  check "later unrelated requests do not take a place"
    (before = b.ticket && J.member "ticket" (only newest) = `String (Int64.to_string b.ticket));
  let older = read ~before () in
  let row = only older in
  check "first distinct exact input, preserving its subsequent intake count"
    (J.member "ticket" row = `String (Int64.to_string a.ticket)
     && J.member "next_before" older = `Null && J.member "observed_turns" row = `Int 2
     && J.member "turn" (J.member "first_opening" row) = `String "7");
  check "neither proposal, receipt, fork id nor task is sent"
    (sanitized receipt older && J.member "fork_id" row = `Null && J.member "task_id" row = `Null);
  check "reading has no effect on the active queue" (J.member "phase" (only (read ())) = `String "waiting")
;;

let evidence directory db =
  let a = submit db "private-call" in
  let running = ok (S.claim db ~keeper ~trace ~now:2.) |> Option.get in
  let settled = ok (S.change db ~now:4. running (Propose
    {text="private-result";runtime="private-runtime";input_tokens=None;output_tokens=None})) in
  let receipt = Option.get (S.receipt settled) in
  ignore (ok (S.change db ~now:5. settled (Acknowledge receipt)));
  let without = report directory in
  check "missing turn log is not negative evidence" (J.member "turn_log" without = `String "unavailable");
  check "queue receipt alone is not an opening" (J.member "latest_opening" (only without) = `Null);
  let path = Filename.concat directory "openings" in
  let line = opening ~trace ~turn:7 a.id receipt in
  Out_channel.with_open_bin path (fun oc ->
    output_string oc (String.concat "\n" [
        opening ~trace:"another" ~turn:2 a.id receipt;
        opening ~trace ~turn:3 a.id "other-receipt";
        opening ~trace ~turn:4 "other-fork" receipt;
        line ]));
  let torn = report directory in
  check "decodable but unterminated is partial" (J.member "turn_log" torn = `String "partial");
  check "wrong trace, fork, receipt and torn rows excluded" (J.member "observed_turns" (only torn) = `Int 0);
  Out_channel.with_open_bin path (fun oc ->
    output_string oc (String.concat "\n" [line; line; opening ~trace ~turn:9 a.id receipt; ""]));
  let exact = report ~current:(Some "successor") directory in
  check "previous lifetime" (J.member "current_trace" (only exact) = `Bool false);
  check "count distinct original turns" (J.member "observed_turns" (only exact) = `Int 2);
  check "latest turn by turn number"
    (J.member "turn" (J.member "latest_opening" (only exact)) = `String "9");
  check "no original text, identity or raw receipt" (sanitized receipt exact);
  Out_channel.with_open_bin path (fun oc -> output_string oc ("broken\n" ^ line ^ "\n"));
  let corrupt = report directory in
  check "malformed rows reported" (J.member "turn_log" corrupt = `String "partial");
  check "positive evidence survives a broken neighbor" (J.member "observed_turns" (only corrupt) = `Int 1);
  Out_channel.with_open_bin path (fun oc ->
    output_string oc (String.concat "\n" [
        opening ~trace ~turn:(-1) a.id receipt;
        opening ~overflow:true ~trace ~turn:8 a.id receipt; ""]));
  let invalid = report directory in
  check "impossible openings are partial" (J.member "turn_log" invalid = `String "partial");
  check "invalid evidence cannot reach the operator" (J.member "latest_opening" (only invalid) = `Null)
;;

let older directory db =
  let a = submit db "a" in
  let b = submit db "b" in
  let c = submit db "c" in
  ignore (ok (S.change db ~now:2. c Cancel));
  let c = Option.get (ok (S.get db ~keeper ~id:c.id)) in
  ignore (ok (S.change db ~now:3. c (Acknowledge (Option.get (S.receipt c)))));
  let first = report ~view:Outstanding directory in
  check "every active row is counted" (J.member "total" (J.member "outstanding" first) = `Int 2);
  check "completed recent row cannot hide backlog" (J.member "fork_id" (only first) = `String b.id);
  check "no log work for waiting rows" (J.member "turn_log" first = `String "not_needed");
  let before = Int64.of_string (J.to_string (J.member "next_before" first)) in
  let second = report ~view:Outstanding ~before directory in
  check "exclusive cursor" (J.member "fork_id" (only second) = `String a.id);
  check "end is exact" (J.member "next_before" second = `Null)
;;

let channel directory db =
  let module D = Keeper_fork_dialogue in
  let require = function Ok value -> value | Error why -> Alcotest.fail why in
  let address = D.address ~workspace:"private-guild" ~channel:"private-channel" ~speaker:"private-user"
      ~receiver:"private-app" ~message:"private-message" ~route:(Discord {parent=None;binding=Exact})
    |> require in
  let d = D.make address ~uid:"private-owner" ~digest:"private-input" ~source:(`Assoc ["member",`String "private"])
    |> require in
  let input : Keeper_fork.input = {keeper;trace;parent=D.audience d;source=Dialogue d;task=None;basis=None;
    route="private-route";persona="private-persona";subject="private-subject";context="private-question"} in
  let r = match ok (S.submit db ~now:1. input) with Created r | Existing r -> r in
  let done_ = ok (S.request_cancel db ~now:2. r) in
  let receipt = Option.get (S.receipt done_) in
  ignore (ok (S.accept_receipt db ~now:3. done_ receipt));
  let channel = report directory in
  check "channel-only pages skip the log" (J.member "turn_log" channel = `String "not_needed");
  let row = only channel in
  check "the kind names the channel without disclosing its address"
    (J.member "kind" row = `String "discord" && J.member "task_id" row = `Null &&
     sanitized receipt row);
  let pair = submit db "second" in
  ignore (ok (S.request_cancel db ~now:4. pair));
  Out_channel.with_open_bin (Filename.concat directory "openings") (fun oc ->
    output_string oc (opening ~trace ~turn:8 r.id receipt ^ "\n"));
  let mixed = report ~limit:2 directory in
  check "mixed page reads the log" (J.member "turn_log" mixed = `String "complete");
  let rows = J.member "rows" mixed |> J.to_list in
  check "a channel cannot acquire a parent opening"
    (List.length rows=2 && List.for_all (fun item ->
       J.member "observed_turns" item = `Int 0 && J.member "latest_opening" item = `Null) rows)
;;

let () =
  let case label f = Alcotest.test_case label `Quick (with_directory f) in
  Alcotest.run "keeper fork dashboard"
    ["read", [case "match the real turn input" evidence; case "active pagination" older;
              case "only exact thought forks of a parent turn" parent_history;
              case "distinct channel handoff" channel]]
;;
