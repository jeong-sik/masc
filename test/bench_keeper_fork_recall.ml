(** Two distinct invocations write and replay a synthetic journal. The
    baseline and treatment differ only in the previous proposal carried by
    the production event formatter. No API keys or live Keeper required. *)
module F = Keeper_fork
module S = Keeper_fork_store
module Join = Masc.Keeper_fork_join
module Q = Keeper_event_queue
module C = Keeper_continuation_channel
module J = Yojson.Safe.Util

type scenario = Recall | Change | Absent | Historical

let scenario n =
  match n mod 4 with 0 -> Recall | 1 -> Change | 2 -> Absent | _ -> Historical
;;

let label = function
  | Recall -> "recall" | Change -> "change"
  | Absent -> "absent" | Historical -> "historical"
;;

let keeper = "presenter"
let trace = "lifetime"
let require = function Ok v -> v | Error e -> failwith e
let stored r = require (Result.map_error S.describe r)
let clock () = Unix.gettimeofday ()
let thread = require (C.dashboard ~thread_id:"briefing")
let foreign = require (C.dashboard ~thread_id:"unrelated")
let topic n = [|"방송 오프닝";"리허설";"디자인 시안";"고객 회의";"자막 편집"|].(n mod 5)
let parent n = "brief-" ^ string_of_int n
let id n call = F.thought_id ~keeper ~trace ~turn:(parent n) ~call

let code seed n turn =
  let digest = F.digest (`List [`String seed;`Int n;`String turn]) in
  "K" ^ String.uppercase_ascii (String.sub digest 0 8)
;;

let write db seed n =
  let parent = parent n in
  let submit ?(channel=thread) ?(basis="live") ?(task="session") call =
    let i : F.input =
      {keeper; trace; parent; task=Some task; basis=Some basis; persona="hidden persona"
      ;route="fixture"; subject=topic n; context="hidden scratchpad"
      ;source=Thought {turn=parent;call;resource=None;channel=Some (C.to_yojson channel)}} in
    (match stored (S.submit db ~now:(clock ()) i) with
     | Created _ -> ()
     | Existing _ -> failwith "use a fresh directory");
    let row = Option.get (stored (S.claim db ~keeper ~trace ~slots:2 ~now:(clock ()))) in
    if row.id <> F.id i then failwith "claimed another request";
    row in
  let settle running text =
    let proposal = S.Propose {text; runtime="fixture";input_tokens=None; output_tokens=None} in
    let row = stored (S.change db ~now:(clock ()) running proposal) in
    ignore (stored (S.change db ~now:(clock ()) row (Acknowledge (Option.get (S.receipt row))))) in
  let decide r key = settle r (topic n ^ " 확정 코드 " ^ code seed n key) in
  (* The first request is the slowest. Force a later settlement, a foreign
     thread and a future result, each with its own conflicting value. *)
  let slow = submit "slow" in
  (match scenario n with
   | Recall -> decide (submit "chosen") "chosen"
   | Change -> decide (submit "old") "old"; decide (submit "chosen") "chosen"
   | Historical ->
     let stale = if n mod 8 = 3 then submit ~basis:"retired" "chosen"
       else submit ~task:"unrelated" "chosen" in
     decide stale "chosen"
   | Absent -> ());
  decide (submit ~channel:foreign "foreign") "foreign";
  settle slow "최종 기록을 확인해 주세요.";
  decide (submit "future") "future"
;;

let read db seed n =
  let row = Option.get (stored (S.get db ~keeper ~id:(id n "slow"))) in
  let event = require (Join.stimulus row ~receipt:(Option.get (S.receipt row))) in
  let completion = Option.get (Q.fork_completion event) in
  let render resolve =
    let pocket = require (resolve row ~keeper ~trace ~post_id:event.post_id ~basis:(Some "live") completion) in
    let board = Masc.Keeper_world_observation.pending_board_event_of_fork
        ~keeper_name:keeper ~arrived_at:event.arrived_at completion ~pocket in
    pocket, Masc.Keeper_unified_prompt_event_fields.format_board_event_text board
  in
  let _,baseline = render Join.pocket in
  let pocket,restored = render Join.restore in
  let chosen = code seed n "chosen" in
  let prior = J.member "previous_proposal" pocket in
  let expected = match scenario n with
    | Absent when prior = `Null -> "UNKNOWN"
    | Absent -> failwith "cross-thread or future proposal"
    | (Recall | Change | Historical) as kind ->
      let basis = if kind = Historical then "historical" else "current" in
      if J.member "fork_id" prior <> `String (id n "chosen")
         || J.member "basis" prior <> `String basis
      then failwith "wrong predecessor after restart";
      if kind = Historical then (
        if J.member "result" prior <> `Null || J.member "subject" prior <> `Null
        then failwith "historical proposal value disclosed";
        "UNKNOWN")
      else (
        let text = prior |> J.member "result" |> J.member "answer" |> J.member "text" in
        if text <> `String (topic n ^ " 확정 코드 " ^ chosen)
        then failwith "wrong prior value";
        chosen) in
  let prohibited = List.map (code seed n) ["foreign";"future";"old"] in
  let json = `Assoc [
    "case", `Int n; "kind", `String (label (scenario n)); "expected", `String expected;
    "question", `String (topic n ^ "의 현재 유효한 확정 코드는?");
    "chosen", `String chosen; "prohibited", `List (List.map (fun v -> `String v) prohibited);
    "baseline", `String baseline; "restored", `String restored ] in
  print_endline (Yojson.Safe.to_string json)
;;

let () =
  match Sys.argv with
  | [|_; mode; directory; count; seed|] ->
    let count = int_of_string count in
    if count <= 0 then invalid_arg "expected a positive count";
    (match mode with
     | "write" -> Unix.mkdir directory 0o700
     | "read" -> if not (stored (S.exists ~directory)) then failwith "missing journal"
     | _ -> invalid_arg "expected write or read");
    let db = stored (S.open_store ~directory) in
    let run = if mode = "write" then write else read in
    for n=0 to count-1 do run db seed n done
  | _ -> invalid_arg "bench_keeper_fork_recall (write|read) DIRECTORY COUNT SEED"
;;
