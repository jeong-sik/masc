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
    let+ found = Talk.said_before db ~channel:a.ak_channel ~thread:a.ak_thread draft in
    match found with
    | None -> `Null
    | Some earlier ->
      match Laws.quoted told (Ask.exchange earlier) with
      | None -> `Null
      | Some (q, r) ->
        `Assoc [ "ask_id", text earlier.ask.ak_id; "turn_index", `Int earlier.ask.ak_turn;
                 "question", optional text q.pc_words; "answer", optional text r.pc_words;
                 "asked_at", optional stamp q.pc_started; "answered_at", optional stamp r.pc_started ]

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

(* Bound the candidates by the size of the transcript. The queue, not
   this query's order, tells us which answers have overtaken which. *)
let candidates db (a : Laws.ask) =
  Ask.found db
    "a.channel=? AND a.thread_id=? AND a.host=? AND a.guest=? AND a.turn_index<? \
     AND a.state='answered' AND r.status='queued' \
     AND q.channel=a.channel AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.is_panel=0 \
     AND r.channel=a.channel AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1 \
     AND r.programme_key=q.programme_key ORDER BY a.turn_index DESC, a.rowid DESC LIMIT ?"
    [ Db.text a.ak_channel; Db.text a.ak_thread; Db.text a.ak_host; Db.text a.ak_guest;
      Db.number a.ak_turn; Db.number most ]

let id (line : Piece.kept) = line.piece.pc_id

let prepared db ~preparing_for ~waiting ~ready (current : Ask.kept) =
  match current.question with
  | Some source when Laws.preview_for preparing_for (Ask.exchange current) ->
    let a = current.ask and target = id source in
    let* pairs = candidates db a in
    let answer key =
      List.find_opt (fun (item : Ask.kept) -> Option.equal String.equal item.ask.ak_reply (Some key)) pairs in
    let relevant (line : Piece.kept) =
      let key = id line in
      if String.equal line.piece.pc_channel a.ak_channel && Laws.queued line.piece &&
         (String.equal target key || Option.is_some (answer key))
      then Some key else None in
    let collect key =
      match answer key with
      | Some ({ question = Some q; reply = Some r; _ } as earlier) ->
        let* reply_ready = ready r in
        let+ question_ready = if reply_ready && not (Laws.began q.piece) then ready q else Ok false in
        (match Laws.prepared_lines a source.piece.pc_programme (Ask.exchange earlier)
                 question_ready reply_ready with
         | Omit -> []
         | Only_answer -> [r]
         | Both_lines -> [q; r])
      | Some _ | None -> Ok [] in
    (match Laws.before_question target (List.filter_map relevant waiting) with
     | None -> Ok []
     | Some keys ->
       let+ history = Masc_result_list.map collect keys in
       List.concat history @ [source])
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
