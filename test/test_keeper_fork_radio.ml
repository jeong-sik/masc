open Alcotest
module F = Keeper_fork
module S = Keeper_fork_store
module R = Keeper_fork_runner
module Station = Keeper_fork_radio
module J = Yojson.Safe.Util

let require = function Ok v -> v | Error detail -> fail detail
let stored result = require (Result.map_error S.describe result)
let keeper = "panelist"
let notice ?(output="line-7") body =
  Station.notice ~keeper ~event:"evt" ~installation:"studio" ~output ~body
;;
let received = Option.get (notice {|{"delivery_id":"source","payload":{"kind":"radio_panel_ask","channel":"fm"}}|})
let invitation = Option.get (Station.wire ~guest:keeper received)

let coordinates =
  ["ask_id",`String "ask"; "channel",`String "fm"; "thread_id",`String "thread"; "guest",`String keeper]
;;
let identity =
  ["webhook_event_id",`String "evt"; "installation",`String "studio"; "output",`String "line-7"]
  @ coordinates
;;

let current ?(review=false) ?(revision="r1") () =
  let question = `Assoc (coordinates @ ["host_text",`String "질문"; "question",`String "자료";
                                        "reply_review_required",`Bool review]) in
  `Assoc (identity @ ["state",`String "open"; "question_revision",`String revision; "question",question])
;;

let original = `Assoc (("question_revision",`String "r1") :: identity)
let accept = {|{"decision":"accept","text":"답변","consent":true}|}
let decline = {|{"decision":"decline","reason":"자료가 부족합니다"}|}
let recorded =
  let segment = `Assoc (coordinates @ ["id",`String "segment"; "speaker",`String keeper;
                                       "kind",`String "voice"; "is_panel",`Bool true]) in
  `Assoc (coordinates @ ["panel_delivery",original; "state",`String "answered"; "segment",segment])
;;
let review =
  `Assoc ["panel_delivery",original; "state",`String "in_review"; "channel",`String "fm";
          "script_id",`String "script"; "revision",`Int 1; "author",`String keeper;
          "panel_ask_id",`String "ask"]
;;

let rewrite value key change =
  let fields = J.to_assoc value in
  `Assoc ((key,change) :: List.remove_assoc key fields)
;;

let with_store f () =
  let directory = Filename.temp_dir "panel-" ".station" in
  Fun.protect ~finally:(fun () ->
    Sys.readdir directory |> Array.iter (fun name -> Sys.remove (Filename.concat directory name));
    Unix.rmdir directory) (fun () ->
    check bool "no creation on inspection" false (stored (S.exists ~directory));
    let db = stored (S.open_store ~directory) in
    check bool "discoverable at boot" true (stored (S.exists ~directory));
    f db)
;;

let admit db payload =
  let snap = require (Station.snapshot invitation payload) in
  let input : F.input =
    {keeper; trace="life"; parent="evt"; task=None; basis=None; persona="speaker"; route="lane";
     subject="radio_panel_ask"; context=snap.context; source=Panel snap.invitation} in
  match stored (S.submit db ~now:1. input) with
  | Created row -> row
  | Existing _ -> fail "unexpected replay"
;;

let draft text : F.draft = {text;runtime="fixture";input_tokens=Some 100;output_tokens=Some 12}

let test_binding () =
  let body = {|{"delivery_id":"source","payload":{"kind":"radio_panel_ask","guest":"panelist"}}|} in
  let bound ~guest output = Option.bind (notice ~output body) (Station.wire ~guest) in
  check bool "neither the name nor a sender-supplied guest can override the actual line" true
    (Option.is_none (bound ~guest:"reporter" "panel-panelist"));
  let rerouted = Option.get (bound ~guest:keeper "a-different-line") in
  check bool "a question from another output cannot satisfy the new line" true
    (Result.is_error (Station.snapshot rerouted (current ())));
  let current = rewrite (current ()) "output" (`String "a-different-line") in
  let accepted = require (Station.snapshot rerouted current) in
  check string "the accepted address stays opaque" "a-different-line" accepted.invitation.output
;;

let test_address () =
  check bool "not every return is a panel question" true
    (Option.is_none (notice {|{"delivery_id":"source","payload":{"kind":"radio_panel_reply"}}|}));
  check bool "ambiguous event" true
    (Option.is_none (notice {|{"delivery_id":"source","payload":{"kind":"radio_panel_ask","kind":"other"}}|}));
  let valid = current () in
  let sealed = require (Station.snapshot invitation valid) in
  check bool "read one occurrence" true (Station.inbox received = `Assoc ["webhook_event_id",`String "evt"]);
  check bool "only one question" true (Yojson.Safe.from_string sealed.context = J.member "question" valid);
  let bad item = check bool "invalid invitation" true (Result.is_error (Station.snapshot invitation item)) in
  List.iter (fun k -> bad (rewrite valid k (`String "another")))
    ["webhook_event_id"; "installation"; "output"; "guest"; "channel"; "ask_id"; "thread_id"; "state"];
  bad (rewrite valid "question" (rewrite (J.member "question" valid) "guest" (`String "other")));
  bad (rewrite valid "reply_script" (`Assoc []));
  bad (rewrite valid "question_revision" `Null)
;;

let test_refusals db =
  let row = admit db (current ()) in
  let refused plan =
    match plan with R.Failed (Rejected _) -> () | _ -> fail "expected refusal before any effect" in
  let send _ _ = fail "unauthorized dispatch" in
  List.iter (fun decision ->
      match Station.prepare invitation row ~read:(fun () -> Ok (current ()))
        ~compute:(fun () -> Error decision) ~send with
      | R.Failed actual -> check bool "typed admission survives the panel" true (actual = decision)
      | _ -> fail "invalidated model must not issue a decision")
    R.[Revalidate_before_model; Station_unavailable; Reservation_released; Reservation_unavailable "busy"];
  refused (Station.prepare invitation row ~read:(fun () -> Ok (current ~revision:"changed" ()))
    ~compute:(fun () -> fail "changed question reached the model") ~send);
  List.iter (fun choice ->
    refused (Station.prepare invitation row ~read:(fun () -> Ok (current ()))
        ~compute:(fun () -> Ok (draft choice)) ~send))
    [ {|{"decision":"accept","text":"words"}|}
    ; {|{"decision":"accept","text":"words","consent":false}|}
    ; {|{"decision":"accept","text":"words","consent":true,"ask_id":"other"}|}
    ; {|{"decision":"accept","text":"words","consent":true,"share_for_review":true}|}
    ; {|{"decision":"accept","text":"words","consent":true,"consent":false}|}
    ; {|{"decision":"decline","reason":"no","consent":true}|}
    ; {|{"decision":"accept","text":" ","consent":true}|}
    ; {|{"decision":"decline","reason":"no"} trailing|} ]
;;

let test_effect review_required model reply expected db =
  let payload = current ~review:review_required () in
  let row = admit db payload in
  let delivery, resolve = Eio.Promise.create () in
  let writes = ref [] in
  let send intent arguments =
    check bool "current dispatch is authorized" true (stored (S.can_issue db intent Authorized));
    check bool "old request lacks the dispatch reservation" false (stored (S.can_issue db row Authorized));
    check bool "revocation during queue wait" false (stored (S.can_issue db intent Revoked));
    writes := arguments :: !writes;
    let observed = stored (S.get db ~keeper ~id:row.id) |> Option.get in
    check string "intent durable before posting" "dispatching" (F.phase_name observed.phase);
    Ok reply in
  let prepare row =
    Station.prepare invitation row ~read:(fun () -> Ok payload)
      ~compute:(fun () -> Ok (draft model)) ~send in
  let deliver (row : S.row) ~receipt = Eio.Promise.resolve resolve row; Ok receipt in
  let hooks : R.hooks = {
    now=Unix.gettimeofday; io={run=(fun f -> f ())};
    active_owner=(fun ~keeper:_ -> Some {trace="life";uid=None;current=(fun () -> true)}); capture=(fun _ -> fail "unexpected capture");
    panel=(fun ~owner:_ ~same_station:_ _ -> R.Prepared prepare);prepare=(fun ~owner:_ -> prepare); deliver;
    observe=(fun _ -> None); error=(fun ~keeper:_ detail -> fail detail)} in
  let completed = Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
      Eio.Switch.run (fun sw ->
        ignore (R.start ~sw db hooks);
        Eio.Promise.await delivery))) in
  check int "one request" 1 (List.length !writes);
  let args = List.hd !writes in
  let granted = if model = accept && review_required then `Bool true else `Null in
  check bool "correct editorial path" true (J.member "submit_for_review" args = granted);
  check bool "no extra sharing" true (J.member "share_for_review" args = `Null);
  List.iter (fun name ->
    check bool "fixed target" true (J.member name args = J.member name original))
    ["webhook_event_id"; "ask_id"; "question_revision"];
  match completed.phase, expected with
  | Ready (Applied (_, proof)), Some state ->
    let evidence = Yojson.Safe.from_string proof in
    check string "recording, review and decline are distinct" state J.(evidence |> member "state" |> to_string)
  | Ready (Uncertain _), None ->
    let closed state = `Assoc (("state",`String state) :: identity) in
    let evidence x = Station.closure_evidence received completed x in
    check bool "ambiguous reply holds the resource" true (S.held completed);
    check bool "a send response is not an inbox script reference" true
      (Option.is_none (evidence (rewrite (closed "open") "reply_script" review)));
    check bool "do not trust a bare answered flag" true (Option.is_none (evidence (closed "answered")));
    check bool "different guest" true
      (Option.is_none (evidence (rewrite (closed "expired") "guest" (`String "other"))));
    check bool "different occurrence" true
      (Option.is_none (evidence (rewrite (closed "expired") "webhook_event_id" (`String "other"))));
    check bool "terminal evidence" true (Option.is_some (evidence (closed "withdrawn")))
  | _ -> fail "unexpected effect classification"
;;

let test_lost_review state db =
  let payload = current ~review:true () in
  let old = admit db payload in
  let claim () = stored (S.claim db ~keeper ~trace:"life" ~now:1.) in
  let change row update = stored (S.change db ~now:2. row update) in
  let active = Option.get (claim ()) in
  let pending = change active (Begin_effect (draft accept, Authorized)) in
  let uncertain = change pending (Writer_exited "lost response") in
  let receipt = Option.get (S.receipt uncertain) in
  let joined = change uncertain (Acknowledge receipt) in
  let p = match old.input.source with Panel p -> p | _ -> fail "missing invitation" in
  let next = {old.input with parent="evt-2";
      source=Panel {p with event="evt-2"; ask="second"}} in
  ignore (stored (S.submit db ~now:3. next));
  check bool "thread held" true (Option.is_none (claim ()));
  let script = `Assoc ["script_id",`String "script"; "revision",`Int 1; "state",`String state] in
  let readback = `Assoc (identity @ ["state",`String "open"; "reply_script",script]) in
  check bool "a replacement recipient cannot answer this notice" true
    (Option.is_none (Station.wire ~guest:"new-guest" received));
  check bool "an active invitation is never eligible for closure" true
    (Option.is_none (Station.closure_evidence received active readback));
  let evidence = Station.closure_evidence received joined in
  List.iter (fun payload ->
    check bool "no premature release" true (Option.is_none (evidence payload)))
    [rewrite readback "ask_id" (`String "another");
     rewrite readback "question_revision" (`String "r1");
     rewrite readback "reply_script" (rewrite script "revision" (`Int 0));
     rewrite readback "reply_script" (rewrite script "state" (`String "unknown"))];
  let closed = change joined (Destination_closed (Option.get (evidence readback))) in
  check bool "closure cannot be consumed again" true
    (Option.is_none (Station.closure_evidence received closed readback));
  check bool "lost response remains uncertain" true
    (closed.phase = joined.phase && S.receipt closed = Some receipt);
  check string "the next invitation can run" (F.id next) (Option.get (claim ())).id
;;

let test_provider_wait db =
  let row = admit db (current ()) in
  let open_ = current () in
  let latest = ref open_ in
  let run () =
    let guard = R.request_guard (fun () -> Station.revalidate invitation row !latest) in
    require (guard ());
    latest := rewrite open_ "state" (`String "withdrawn");
    check bool "withdrawn after an earlier authorization" true (Result.is_error (guard ()));
    latest := open_;
    check bool "a retry cannot bypass withdrawal" true (Result.is_error (guard ()));
    check bool "a new revision cannot use the sealed context" true
      (Result.is_error (Station.revalidate invitation row (current ~revision:"r2" ())));
    let same = rewrite open_ "question"
        (rewrite (J.member "question" open_) "phase" (`String "playing")) in
    require (Station.revalidate invitation row same) in
  Eio_main.run (fun _ -> run ())
;;

let test_availability () =
  let code s = "code", `String s in
  let failed pairs = Some (`Assoc ["structuredContent", `Assoc pairs]) in
  List.iter (fun s -> check bool "transient" true (Station.inbox_unavailable (failed [code s])))
    ["controller_busy"; "unavailable"];
  List.iter (fun reply -> check bool "no inferred retry" false (Station.inbox_unavailable reply))
    [None; failed [code "refused"]; failed ["message",`String "controller_busy"];
     failed [code "unavailable"; code "refused"];
     Some (`Assoc ["structuredContent", `Assoc [code "controller_busy"];
                   "structuredContent", `Assoc []])]
;;

let () =
  let case name f = test_case name `Quick (with_store f) in
  let declined = `Assoc (coordinates @ ["panel_delivery",original; "state",`String "declined"]) in
  run "forked panel guest"
    ["invitation", [test_case "installation guest bindings" `Quick test_binding;
                    test_case "transient inbox responses only" `Quick test_availability;
                    test_case "exact recipient and question" `Quick test_address;
                    case "fresh invitation after model wait" test_provider_wait;
                    case "drift, consent and destination" test_refusals];
     "acknowledgement", [
       case "review commit survived response loss" (test_lost_review "in_review");
       case "script changes own the next action" (test_lost_review "changes_requested");
       case "editor first" (test_effect true accept review (Some "in_review"));
       case "recording" (test_effect false accept recorded (Some "recorded"));
       case "decline" (test_effect true decline declined (Some "declined"));
       case "no substitution of a recording for review" (test_effect true accept recorded None);
       case "wrong receipt" (test_effect false accept
         (rewrite recorded "panel_delivery" (rewrite original "question_revision" (`String "other"))) None)
     ]]
;;
