(* A delivery receipt belongs to the controller that actually retained the
   invitation. A successful shelf read is still not a reply to that host. *)
module Draft = Radio_script_cases
module Review = Radio_store.Review_turns
module Script = Radio_store.Script

open Radio_desk_fixture
open Result.Syntax

let original ?id ?programme db =
  Review.controller_ready db ~generation:1;
  let notice = Draft.submit ~recover:true ?id ?programme db ~author:"rin" (Draft.presenter ()) in
  Alcotest.(check bool) "sender owns the invitation" true
    (write db (fun writer -> Signals.claim writer notice));
  notice

let confirm db (notice : Signal.kept) ~at =
  Alcotest.(check bool) "the desk retained the invitation" true
    (write db (fun writer -> Signals.delivered writer notice.id ~receipt:(Draft.event notice) ~at))

let delivered db =
  let first = original db in
  confirm db first ~at:102.;
  first

let prepare db notice =
  let receipt = ref None in
  let more detail =
    receipt := Review.receipt detail ~passage:None;
    Ok [] in
  let grant = Draft.event notice in
  let _page = accepted (Draft.read_page db ~more (Some "editor") (Some grant)
                          [ "webhook_event_id", `String grant ]) in
  require "the independent editor read the invited revision" !receipt

let recover ?(at = 104.) ?(current = fun _ -> Ok true) (notice : Signal.kept) writer =
  let channel = "main" in
  let* pending = Script.outstanding (Database.reading writer) ~channel () in
  Script.recover_unread writer ~installation:Draft.installation ~channel ~enabled:true
    ~outputs:[notice.binding] ~pending ~current ~at

let programmes = Alcotest.(check (list string))

let unchanged db (notice : Signal.kept) =
  Alcotest.(check string) "original invitation" notice.id (Draft.latest db).id;
  Alcotest.(check int) "nothing queued for another delivery" 0 (List.length (due db))

let replacement db (first : Signal.kept) =
  programmes "only the programme whose letter was replaced" ["show"] (write db (recover first));
  let next = next db in
  Alcotest.(check bool) "a new message" false (String.equal first.id next.id);
  Draft.check_delivery db "previous event is no longer current" first None;
  Draft.check_delivery db "same script revision, new event" next (Some (Draft.draft, 1));
  next

let once db =
  let first = original db in
  Review.controller_ready db ~generation:2;
  programmes "the reservation alone is not a receipt" [] (write db (recover ~at:101.5 first));
  confirm db first ~at:102.;
  programmes "the receiving controller is still here" [] (write db (recover ~at:103. first));
  let reply = prepare db first in
  Review.controller_ready db ~generation:3;
  Review.returned db ~generation:2 reply;
  let second = replacement db first in
  Alcotest.(check bool) "claim the replacement" true
    (write db (fun writer -> Signals.claim writer second));
  confirm db second ~at:105.;
  Review.controller_ready db ~generation:4;
  programmes "a replacement cannot start a chain" [] (write db (recover ~at:106. second));
  unchanged db second

let read db =
  let first = delivered db in
  Review.returned db ~generation:1 (prepare db first);
  Review.controller_ready db ~generation:2;
  programmes "the current controller returned the revision" [] (write db (recover first));
  unchanged db first

let withdrawn db =
  let other = String.make 64 'e' in
  let first = original db in
  let second = original ~id:other ~programme:"evening" db in
  confirm db first ~at:102.;
  confirm db second ~at:103.;
  Review.controller_ready db ~generation:2;
  let current (kept : Script.kept) = Ok (String.equal kept.script.sc_id other) in
  programmes "only one programme still has its sources" ["evening"] (write db (recover ~current first));
  let queued = next db in
  Draft.check_delivery db "only its invitation can leave" queued (Some (other, 1));
  Alcotest.(check string) "no change to the first script" first.id (Draft.latest db).id;
  Review.controller_ready db ~generation:3;
  programmes "a later controller cannot revive the refused delivery" [] (write db (recover ~at:105. first));
  Alcotest.(check string) "still one invitation" queued.id (next db).id

let failed_commit db =
  let first = delivered db in
  Review.controller_ready db ~generation:2;
  let prepared = ref false in
  let failed = Database.transaction db (fun writer ->
    let* changed = recover first writer in
    programmes "a replacement was prepared" ["show"] changed;
    Alcotest.(check bool) "replacement visible inside transaction" false
      (String.equal (Draft.latest db).id first.id);
    (* The real script row accepts the update. Only COMMIT rejects the
       missing segment, after the invitation and the event both changed. *)
    let* _ = Database.change writer "PRAGMA defer_foreign_keys = ON" [] in
    let+ rows = Database.change writer
        "UPDATE radio_scripts SET voice_segment_id = 'absent' WHERE script_id = ?"
        [ Addon_database.text Draft.draft ] in
    Alcotest.(check int) "one invalid reference was staged" 1 rows;
    prepared := true) in
  Alcotest.(check bool) "the transaction body succeeded" true !prepared;
  Alcotest.(check bool) "SQLite refused the commit" true (Result.is_error failed);
  unchanged db first;
  let _next = replacement db first in
  ()

let reopened (first : Signal.kept) db =
  Review.controller_ready db ~generation:2;
  programmes "a new connection cannot infer an unread letter from the outbox" []
    (write db (recover first));
  unchanged db first
