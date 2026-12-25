(* The part of radio-store-driver that addons/tests/test_radio_panel_in_ocaml.py
   asks. The id of a question is random, so a request that asks one also says
   under which name both sides keep it. *)

module Ask = Radio_store.Ask
module Database = Radio_store.Database
module Db = Addon_database
module Laws = Radio_panel_laws
module Panel = Radio_store.Panel
module Piece = Radio_store.Piece
module Signal = Radio_store.Signal
module Talk = Radio_store.Talk

let ( let* ) = Result.bind
let instant_or_nothing = Radio_shift_requests.instant_or_nothing
let nothing = Radio_shift_requests.nothing
let or_nothing = Radio_shift_requests.or_nothing
let or_null = Radio_shift_requests.or_null
let texts = Radio_signal_requests.texts
let written = Radio_shift_requests.written
let instant at = `Float at
let yes answer = Result.map (fun answer -> `Bool answer) answer

let asked ({ ask; reason; updated_at; _ } : Ask.kept) =
  `Assoc
    [ "id", written ask.ak_id; "state", written (Ask.state_to_string ask.ak_state); "turn", `Int ask.ak_turn;
      "reply", or_null written ask.ak_reply; "callout", or_null written ask.ak_callout;
      "reason", or_null written reason; "updated", `Float updated_at ]

let all found = `List (List.map asked found)

let words (piece : Piece.kept option) =
  or_null written (Option.bind piece (fun (piece : Piece.kept) -> piece.piece.pc_words))

let started (piece : Piece.kept option) =
  or_null instant (Option.bind piece (fun (piece : Piece.kept) -> piece.started_at))

let exchange (kept : Ask.kept) =
  `Assoc
    [ "id", written kept.ask.ak_id; "question", words kept.question; "answer", words kept.reply;
      "asked", started kept.question; "answered", started kept.reply ]

let opening (kept : Ask.kept) =
  `Assoc
    [ "host", written kept.ask.ak_host; "guest", written kept.ask.ak_guest; "question", words kept.question;
      "answer", words kept.reply ]

let turn (kept : Ask.kept) =
  let question = Option.map (fun (piece : Laws.piece) -> piece.pc_id) (Laws.question (Ask.exchange kept)) in
  `Assoc
    [ "host", written kept.ask.ak_host; "guest", written kept.ask.ak_guest; "channel", written kept.ask.ak_channel;
      "question", or_null written question; "reply", or_null written kept.ask.ak_reply;
      "state", written (Ask.state_to_string kept.ask.ak_state) ]

let floor (kept : Ask.kept) =
  let reply = Option.map (fun (piece : Piece.kept) ->
      `Assoc
        [ "status", written (Piece.status_to_string piece.piece.pc_status);
          "started", or_null instant piece.started_at; "ends", or_null instant piece.ends_at ]) kept.reply in
  `Assoc [ "id", written kept.ask.ak_id; "reply", Option.value reply ~default:`Null ]

let decision ((kept : Ask.kept), decision) =
  let said = match decision with Laws.Accepts -> "accept" | Laws.Passes -> "decline" in
  `Assoc [ "id", written kept.ask.ak_id; "decision", written said; "at", `Float kept.updated_at ]

let piece (kept : Piece.kept) =
  `Assoc
    [ "id", written kept.piece.pc_id; "kind", written (Piece.sort_to_string kept.piece.pc_sort);
      "name", or_null written kept.speaker_name; "title", or_null written kept.title;
      "file", or_null written kept.file; "track", or_null written kept.track; "duration", `Float kept.duration;
      "created", `Float kept.created_at ]

let outcome : Yojson.Safe.t list -> (Panel.decision, string) result = function
  | [ `String "answers"; `String reply; callout; `Bool shared ] ->
    Result.map (fun callout -> Panel.Answers { reply; callout; shared }) (or_nothing callout)
  | [ `String "declines"; `String reason ] -> Ok (Panel.Declines reason)
  | [ `String "withdraws"; `String reason ] -> Ok (Panel.Withdraws reason)
  | _ -> Error "not a decision"

let turn_or_nothing = function
  | `Int turn -> Ok (Some turn)
  | `Null -> Ok None
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _ -> Error "a turn or nothing"

let draft : Yojson.Safe.t list -> (Laws.draft, string) result = function
  | [ `String df_host; `String df_guest; prompt; `String df_words; answer; programme; ask; before; `List told ] ->
    let* df_prompt = or_nothing prompt in
    let* df_answer = or_nothing answer in
    let* df_programme = or_nothing programme in
    let* df_ask = or_nothing ask in
    let* df_before = turn_or_nothing before in
    let* df_told = texts told in
    Ok { Laws.df_host; df_guest; df_prompt; df_words; df_answer; df_programme; df_ask; df_before; df_told }
  | _ -> Error "not a draft"

(* Asks, and gives the record and its review the names that Python's get too. *)
let named db name ~question ~guest ~prompt ~review ~at =
  let* kept = Panel.ask db ~question ~guest ~prompt ~review ~at in
  let* wanted = Signal.digest [ `String "panel-reply-review"; `String kept.ask.ak_id ] in
  let right = Option.equal String.equal kept.review (if review then Some wanted else None) in
  let* its_review = Signal.digest [ `String "review"; `String name ] in
  let* (_ : int) =
    Database.change db "UPDATE panel_asks SET id = ?1, reply_review_id = ?2 WHERE id = ?3"
      [ Db.text name; Db.text_or_null (Option.map (fun _ -> its_review) kept.review); Db.text kept.ask.ak_id ] in
  let* there = Ask.find (Database.reading db) name in
  Ok (`Assoc [ "right", `Bool right; "turn", or_null turn there ])

let kept db id = Result.bind (Ask.find db id) (Option.to_result ~none:"no such question")

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "ask"; `String name; `String question; `String guest; `String prompt; `Bool review; `Float at ] ->
    Database.transaction db (fun db -> named db name ~question ~guest ~prompt ~review ~at)
  | `List [ `String "decide"; `String ask; `List decided; `Float at ] ->
    let* decision = outcome decided in
    yes (Database.transaction db (fun db -> Panel.decide db ask decision ~at))
  | `List [ `String "expire questions"; `String channel; `Float cutoff; `Float at ] ->
    Result.map all (Database.transaction db (fun db -> Panel.expire db ~channel ~cutoff ~at))
  | `List [ `String "close the talk"; `String channel; `String reason; `Float at ] ->
    Result.map (fun ended -> `Int ended)
      (Database.transaction db (fun db -> Panel.close_channel db ~channel ~reason ~at))
  | `List [ `String "withdraw before"; `String channel; `Float start; `Float at ] ->
    nothing (Database.transaction db (fun db -> Panel.withdraw_before db ~channel start ~at))
  | `List [ `String "withdraw unheard"; `Float now ] ->
    nothing (Database.transaction db (fun db -> Panel.withdraw_unheard db ~now))
  | `List [ `String "undecided"; channel; guest; host; cutoff ] ->
    let* channel = or_nothing channel in
    let* guest = or_nothing guest in
    let* host = or_nothing host in
    let* cutoff = instant_or_nothing cutoff in
    Result.map all (Panel.undecided db ?channel ?guest ?host ?cutoff ())
  | `List [ `String "inbox"; channel; guest; `Float cutoff ] ->
    let* channel = or_nothing channel in
    let* guest = or_nothing guest in
    Result.map all (Panel.inbox db ?channel ?guest ~cutoff ())
  | `List [ `String "answerable"; `String ask; `String question; `Float cutoff ] ->
    yes (Panel.answerable db ask ~question ~cutoff)
  | `List [ `String "awaits answer"; `String channel; `String programme; `Float cutoff; `List wanted ] ->
    let may_wait (kept : Ask.kept) =
      Option.fold ~none:false ~some:(fun question -> List.mem (written question) wanted) kept.ask.ak_question in
    yes (Panel.awaits_answer db ~channel ~programme ~cutoff ~may_wait)
  | `List [ `String "invitation"; `String installation; `String event; `String guest ] ->
    Result.map (or_null (fun ((kept : Ask.kept), output) -> `List [ written kept.ask.ak_id; written output ]))
      (Panel.invitation db ~installation ~event ~guest)
  | `List [ `String "asked by"; `String piece ] -> Result.map (or_null asked) (Ask.by_question db piece)
  | `List [ `String "context"; `String piece; `Float now ] -> yes (Talk.context_holds db piece ~now)
  | `List [ `String "reply may air"; `String piece; `Bool starting; `Float now ] ->
    yes (Talk.reply_may_air db piece ~starting ~now)
  | `List [ `String "check sources"; `List sources; `Float now ] ->
    let* sources = texts sources in
    nothing (Talk.check_sources db sources ~now)
  | `List [ `String "attach sources"; `String reply; `List sources ] ->
    let* sources = texts sources in
    nothing (Database.transaction db (fun db -> Talk.attach_sources db ~reply sources))
  | `List [ `String "floor"; `String channel; `String programme ] ->
    Result.map (or_null floor) (Talk.floor db ~channel ~programme)
  | `List [ `String "leave floor"; `String channel; programme ] ->
    let* programme = or_nothing programme in
    nothing (Database.transaction db (fun db -> Talk.leave_floor db ~channel ~programme))
  | `List [ `String "hands back"; `String channel; `String thread; `String ask; reply; `Float now ] ->
    let* reply = or_nothing reply in
    yes (Talk.hands_back db ~channel ~thread ~ask ?reply ~now ())
  | `List [ `String "answer before"; `String ask; `String programme; `Float now ] ->
    let* kept = kept db ask in
    Result.map (or_null instant) (Talk.answer_before db kept ~programme ~now)
  | `List [ `String "note song"; `String ask; `String programme ] ->
    let* kept = kept db ask in
    nothing (Database.transaction db (fun db -> Talk.note_song db kept ~programme))
  | `List [ `String "after song"; `String ask ] -> yes (Talk.after_song db ask)
  | `List [ `String "said before"; `String channel; `String thread; `List words ] ->
    let* draft = draft words in
    Result.map (or_null exchange) (Talk.said_before db ~channel ~thread draft)
  | `List [ `String "opening"; `String channel; `String thread; `List told ] ->
    let* told = texts told in
    Result.map (or_null opening) (Talk.opening db ~channel ~thread ~told)
  | `List [ `String "latest turn"; `String thread ] -> Result.map (or_null turn) (Talk.latest_turn db thread)
  | `List [ `String "participants"; `String thread; `String invitation ] ->
    Result.map (fun names -> `List (List.map written names)) (Talk.participants db ~thread ~invitation)
  | `List [ `String "decided early"; `String channel; `String host; `String programme; ask; `Float now ] ->
    let* ask = or_nothing ask in
    Result.map (fun decisions -> `List (List.map decision decisions))
      (Talk.decided_early db ~channel ~host ~programme ?ask ~now ())
  | `List [ `String "callout"; `String channel; host; since ] ->
    let* host = or_nothing host in
    let* since = instant_or_nothing since in
    Result.map (or_null asked) (Talk.callout db ~channel ?host ?since ())
  | `List [ `String "heard in"; `String channel; `String thread; `Bool words_only; `Int most ] ->
    Result.map (fun pieces -> `List (List.map piece pieces))
      (Piece.heard_in db ~channel ~thread ~words_only ~most)
  | request -> Radio_signal_requests.act db request
