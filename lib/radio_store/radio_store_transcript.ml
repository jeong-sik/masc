module Ask = Radio_store_ask
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Piece = Radio_store_piece
module Talk = Radio_store_talk

open Result.Syntax

let most = 10

let aired db ~channel ~thread ~words_only =
  Piece.heard_in db ~channel ~thread ~words_only ~most

let text s = `String s
let stamp n = `Float (Instant.instant n)
let optional f = Option.fold ~none:`Null ~some:f

let quoted db ~channel ~thread (draft : Laws.draft) =
  let+ found = Talk.said_before db ~channel ~thread draft in
  Option.bind found (fun (earlier : Ask.kept) ->
    let show ((q : Laws.piece), (r : Laws.piece)) =
      `Assoc [ "ask_id", text earlier.ask.ak_id; "turn_index", `Int earlier.ask.ak_turn;
               "question", optional text q.pc_words; "answer", optional text r.pc_words;
               "asked_at", optional stamp q.pc_started; "answered_at", optional stamp r.pc_started ] in
    Option.map show (Laws.quoted draft.df_told (Ask.exchange earlier)))

(* Compare the words listeners heard. Keep the private production
   prompt out of the query and the result. *)
let previous db ~programme ~told ~answer (a : Laws.ask) (question : Laws.piece) =
  match question.pc_words with
  | None -> Ok `Null
  | Some words ->
    let draft =
      { Laws.df_host = a.ak_host; df_guest = a.ak_guest; df_prompt = None;
        df_words = words; df_answer = answer; df_programme = programme;
        df_ask = None; df_before = Some a.ak_turn; df_told = told } in
    let+ found = quoted db ~channel:a.ak_channel ~thread:a.ak_thread draft in
    Option.value found ~default:`Null

let proposed ~author ~programme ~reference copy =
  match Radio_store_copy.invitation copy, Radio_store_copy.words copy with
  | Some (thread, invite), Some words ->
    let prompt = Option.value invite.question ~default:words in
    let draft = { Laws.df_host = author; df_guest = invite.guest; df_prompt = Some prompt;
                  df_words = words; df_answer = None; df_programme = programme;
                  df_ask = reference; df_before = None; df_told = [] } in
    Some (thread, draft)
  | None, _ | Some _, None -> None

let prior db ~channel ~author ~programme copy =
  match proposed ~author ~programme:(Some programme) ~reference:None copy with
  | None -> Ok None
  | Some (thread, draft) ->
    let+ found = Talk.said_before db ~channel ~thread draft in
    Option.map (fun (earlier : Ask.kept) -> earlier.ask.ak_id) found

let repeated db ~channel ~author ~reference (copy : Radio_store_copy.t) =
  match copy with
  | Presents { about = { repeats = Some id; _ }; _ } when String.equal id reference ->
    (match proposed ~author ~programme:None ~reference:(Some id) copy with
     | None -> Ok None
     | Some (thread, draft) -> quoted db ~channel ~thread draft)
  | Presents _ | Reads _ | Answers _ -> Ok None

let opening db ~channel ~thread ~told =
  let+ first = Talk.opening db ~channel ~thread ~told in
  match first with
  | None -> `Null
  | Some pair ->
    match Laws.quoted told (Ask.exchange pair) with
    | None -> `Null
    | Some (q, r) ->
      `Assoc [ "thread_id", text thread; "host", text pair.ask.ak_host; "guest", text pair.ask.ak_guest;
               "question", optional text q.pc_words; "answer", optional text r.pc_words ]

(* Restrict each read to the next positions in the actual playout.
   A newer invitation can have its answer well behind the target. *)
let candidates db (a : Laws.ask) ids =
  let* ids = Radio_store_column.texts ids in
  Ask.found db
    ~from:"json_each(?) pos CROSS JOIN panel_asks a ON a.reply_segment_id=pos.value"
    "a.channel=? AND a.thread_id=? AND a.host=? AND a.guest=? AND a.turn_index<? \
     AND a.state='answered' AND r.status='queued' \
     AND q.channel=a.channel AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.is_panel=0 \
     AND r.channel=a.channel AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1 \
     AND r.programme_key=q.programme_key ORDER BY pos.key"
    [ ids; Db.text a.ak_channel; Db.text a.ak_thread; Db.text a.ak_host; Db.text a.ak_guest;
      Db.number a.ak_turn ]

let id (line : Piece.kept) = line.piece.pc_id

let prepared db ~preparing_for ~waiting ~ready (current : Ask.kept) =
  match current.question with
  | Some source when Laws.preview_for preparing_for (Ask.exchange current) ->
    let a = current.ask and target = id source in
    let relevant (line : Piece.kept) =
      let p = line.piece in
      if String.equal p.pc_channel a.ak_channel && Laws.queued p &&
         (String.equal target p.pc_id || (p.pc_panel && Laws.said_by a a.ak_guest p))
      then Some p.pc_id else None in
    let collect acc (earlier : Ask.kept) =
      match earlier.question, earlier.reply with
      | Some q, Some r ->
        let* reply_ready = ready r in
        let+ question_ready = if reply_ready && not (Laws.began q.piece) then ready q else Ok false in
        (match Laws.prepared_lines a source.piece.pc_programme (Ask.exchange earlier)
                 question_ready reply_ready with
         | Omit -> acc
         | Only_answer -> r :: acc
         | Both_lines -> q :: r :: acc)
      | None, _ | Some _, None -> Ok acc in
    let rec more acc = function
      | [] -> Ok acc
      | _ when List.length acc >= most -> Ok acc
      | keys ->
        let* rows = candidates db a (List.take most keys) in
        add acc rows (List.drop most keys)
    and add acc rows rest =
      match rows with
      | [] -> more acc rest
      | _ when List.length acc >= most -> Ok acc
      | item :: tail ->
        let* acc = collect acc item in
        add acc tail rest in
    (match Laws.before_question target [] (List.filter_map relevant waiting) with
     | None -> Ok []
     | Some keys -> more [source] keys)
  | Some _ | None -> Ok []

type t = {
  lines : Piece.kept list;
  opening : Yojson.Safe.t;
  previous : Yojson.Safe.t;
  private_replies : string list;
}

let recent lines = List.rev (List.take most (List.rev lines))

let for_invitation db ~delivery ~preparing_for ~waiting ~ready (current : Ask.kept) =
  let a = current.ask in
  let channel = a.ak_channel and thread = a.ak_thread in
  let* public = aired db ~channel ~thread ~words_only:delivery in
  let* pending = prepared db ~preparing_for ~waiting ~ready current in
  let lines = recent (public @ pending) in
  let told = if delivery then List.map id lines else [] in
  let private_replies = List.filter_map (fun (p : Piece.kept) ->
      if p.piece.pc_panel && Option.is_none p.started_at then Some (id p) else None) lines in
  let* opening = opening db ~channel ~thread ~told in
  let+ previous = match Laws.question (Ask.exchange current) with
    | None -> Ok `Null
    | Some q -> previous db ~programme:q.pc_programme ~told ~answer:None a q in
  { lines; opening; previous; private_replies }
