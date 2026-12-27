module Aspect = Design_studio_aspect
module Decides = Design_studio_decides
module Protocol = Design_studio_protocol
module Store = Design_studio_store
module Words = Design_studio_words

open Result.Syntax

type shot = { frame : string; width : int; height : int; picture : string; glance : string }

let shot ({ frame; width; height; picture; glance; outline = _; facts = _ } : Protocol.shown) =
  { frame; width; height; picture; glance }

type common = { same : Aspect.t list; near : Aspect.t list }

type said =
  | This of int
  | Alike
  | None_of_them
  | In_words

type answer = {
  said : said;
  because : Aspect.t list;
  words : string;
  who : string option;
  at : float;
}

type ending =
  | Answered of answer
  | Withdrawn of string
  | Reached_nobody of string

type state =
  | Open
  | Taken_back of string
  | Ended of ending

type t = {
  design : string;
  round : int;
  ask : string;
  question : string;
  decides : Decides.t option;
  because : string option;
  lot : int list;
  differ : Aspect.t list;
  common : common option;
  shown : (int * shot list) list;
  who : string;
  at : float;
  state : state;
}

type fresh = {
  design : string;
  question : string;
  decides : Decides.t;
  because : string option;
  lot : int list;
  differ : Aspect.t list;
  common : common option;
  shown : (int * shot list) list;
  who : string;
}

type put =
  | Already of t
  | Asked of { round : t; instead_of : t option }

(* -- What stands in a row. -- *)

let shot_shape = Argument_shape.(closed (
    let+ frame = need "frame" text and+ width = need "width" count and+ height = need "height" count
    and+ picture = need "picture" Words.sha and+ glance = need "glance" Words.sha in
    { frame; width; height; picture; glance }))

let shot_json { frame; width; height; picture; glance } : Yojson.Safe.t =
  `Assoc [ "frame", `String frame; "width", `Int width; "height", `Int height; "picture", `String picture;
           "glance", `String glance ]

(* An object, with the shots by the number of their draft. *)
let shown_shape =
  let numbered (n, shots) = match int_of_string_opt n with
    | Some n -> Ok (n, shots)
    | None -> Error (Printf.sprintf "has %S where the number of a draft belongs" n) in
  Argument_shape.(checked (Masc_result_list.map numbered) (by_name (many shot_shape)))

let shown_json shown : Yojson.Safe.t =
  `Assoc (List.map (fun (n, shots) -> string_of_int n, `List (List.map shot_json shots)) shown)

let lot_shape = Argument_shape.(many (whole ~least:1 ~most:largest))
let lot_json lot : Yojson.Safe.t = `List (List.map (fun n -> `Int n) lot)

let aspects_shape = Argument_shape.many Aspect.word
let aspects aspects = Store.texts (List.map Aspect.text aspects)

(* These two are endings as an answer is, and stand in the same place, with their
   reason where the words of an answer stand. *)
let withdrawn = "withdrawn"
let reached_nobody = "nobody"

let said_text = function
  | This _ -> "this"
  | Alike -> "alike"
  | None_of_them -> "none"
  | In_words -> "words"

let said_of_text text draft = match draft with
  | Some n when String.equal text (said_text (This n)) -> Ok (This n)
  | Some _ | None ->
    let without_a_draft = List.map (fun said -> said_text said, said) [ Alike; None_of_them; In_words ] in
    Option.to_result (List.assoc_opt text without_a_draft) ~none:("a round cannot end as " ^ text)

let columns =
  "design, round, ask, question, lot, differ, shown, rounds.who, rounds.at, why, \
   answer, draft, picks.because, words, picks.who, picks.at, request, decides, round_because.because, same, near"

let ending row =
  let* kind = Store.text_or_null_at row 10 in
  let because say = Result.map (fun why -> Some (say why)) (Store.text_at row 13) in
  match kind with
  | None -> Ok None
  | Some kind when String.equal kind withdrawn -> because (fun why -> Withdrawn why)
  | Some kind when String.equal kind reached_nobody -> because (fun why -> Reached_nobody why)
  | Some kind ->
    let* draft = Store.number_or_null_at row 11 in
    let* said = said_of_text kind draft in
    let* because = Store.json_at aspects_shape row 12 in
    let* words = Store.text_at row 13 in
    let* who = Store.text_or_null_at row 14 in
    let+ at = Store.real_at row 15 in
    Some (Answered { said; because; words; who; at })

let of_row row =
  let* design = Store.text_at row 0 in
  let* round = Store.number_at row 1 in
  let* ask = Store.text_at row 2 in
  let* question = Store.text_at row 3 in
  let* lot = Store.json_at lot_shape row 4 in
  let* differ = Store.json_at aspects_shape row 5 in
  let* shown = Store.json_at shown_shape row 6 in
  let* who = Store.text_at row 7 in
  let* at = Store.real_at row 8 in
  let* taken_back = Store.text_or_null_at row 9 in
  let* decides = Store.text_or_null_at row 17 in
  let* decides = match decides with
    | None -> Ok None
    | Some word -> Result.map Option.some (Decides.of_text word) in
  let* because = Store.text_or_null_at row 18 in
  let* same = Store.text_or_null_at row 19 in
  let* common = match same with
    | None -> Ok None
    | Some (_ : string) ->
      let* same = Store.json_at aspects_shape row 19 in
      let+ near = Store.json_at aspects_shape row 20 in
      Some { same; near } in
  let+ ending = ending row in
  (* An answer that somebody gave before the host closed the question counts. *)
  let state = match ending, taken_back with
    | Some ending, (Some _ | None) -> Ended ending
    | None, Some why -> Taken_back why
    | None, None -> Open in
  { design; round; ask; question; decides; because; lot; differ; common; shown; who; at; state }

let request_of_row row = Store.json_at Argument_shape.anything row 16

(* -- Reading them. -- *)

let select more =
  Printf.sprintf "SELECT %s FROM rounds LEFT JOIN round_decides USING (design, round) \
                  LEFT JOIN round_because USING (design, round) LEFT JOIN round_common USING (design, round) \
                  LEFT JOIN taken_back USING (design, round) LEFT JOIN picks USING (design, round) %s" columns more

let find db ~design round =
  Store.first db (select "WHERE design = ? AND round = ?") [ Store.text design; Store.number round ] of_row

let open_of db design =
  Store.first db (select "WHERE design = ? AND why IS NULL AND answer IS NULL") [ Store.text design ] of_row

let asks_the_same (round : t) ~question ~decides ~because ~drafts =
  let sorted = List.sort Int.compare in
  String.equal round.question question && round.decides = Some decides
  && Option.equal String.equal round.because because && List.equal Int.equal (sorted round.lot) (sorted drafts)

let waiting db =
  Store.rows db (select "WHERE answer IS NULL ORDER BY rounds.seq") [] (fun row ->
      let* round = of_row row in
      let+ request = request_of_row row in
      round, request)

let newest_of db design =
  Result.map Option.join
    (Store.first db "SELECT MAX(round) FROM rounds WHERE design = ?" [ Store.text design ]
       (fun row -> Store.number_or_null_at row 0))

let of_design db design =
  Store.rows db (select "WHERE design = ? ORDER BY round DESC") [ Store.text design ] of_row

let newest db ~most = Store.rows db (select "ORDER BY rounds.seq DESC LIMIT ?") [ Store.number most ] of_row

let newest_taken db ~most =
  Store.rows db (select "WHERE draft IS NOT NULL ORDER BY picks.seq DESC LIMIT ?") [ Store.number most ] of_row

let taken (round : t) = match round.state with
  | Ended (Answered ({ said = This n; _ } as answer)) -> Some (n, answer)
  | Ended (Answered { said = Alike | None_of_them | In_words; _ } | Withdrawn _ | Reached_nobody _)
  | Taken_back _ | Open -> None

(* -- Writing them down. -- *)

let say_that_it_is_taken_back db ~design ~round ~why ~who ~now =
  Store.add db "INSERT INTO taken_back(design, round, why, who, at) VALUES (?, ?, ?, ?, ?)"
    [ Store.text design; Store.number round; Store.text why; Store.text who; Store.real now ]

(* The person reads it. *)
let another_question = "새 물음으로 바꿨습니다."

let put store ~now ~request { design; question; decides; because; lot; differ; common; shown; who } =
  Store.write store (fun db ->
      let* before = open_of db design in
      match before with
      | Some round when asks_the_same round ~question ~decides ~because ~drafts:lot -> Ok (Already round)
      | Some _ | None ->
        let* () = match before with
          | None -> Ok ()
          | Some { round; _ } -> say_that_it_is_taken_back db ~design ~round ~why:another_question ~who ~now in
        let* last = newest_of db design in
        let round = 1 + Option.value last ~default:0 in
        (* The host remembers its questions for longer than this folder may last. *)
        let ask = Printf.sprintf "%s:%d:%.0f" design round now in
        let round = { design; round; ask; question; decides = Some decides; because; lot; differ; common; shown; who;
                      at = now; state = Open } in
        let* () = Store.add db
            "INSERT INTO rounds(design, round, ask, request, question, lot, differ, shown, who, at) \
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
            [ Store.text design; Store.number round.round; Store.text ask; Store.json (request round);
              Store.text question; Store.json (lot_json lot); aspects differ; Store.json (shown_json shown);
              Store.text who; Store.real now ] in
        let* () = Store.add db "INSERT INTO round_decides(design, round, decides) VALUES (?, ?, ?)"
            [ Store.text design; Store.number round.round; Store.text (Decides.text decides) ] in
        let* () = match because with
          | None -> Ok ()
          | Some because ->
            Store.add db "INSERT INTO round_because(design, round, because) VALUES (?, ?, ?)"
              [ Store.text design; Store.number round.round; Store.text because ] in
        let+ () = match common with
          | None -> Ok ()
          | Some { same; near } ->
            Store.add db "INSERT INTO round_common(design, round, same, near) VALUES (?, ?, ?, ?)"
              [ Store.text design; Store.number round.round; aspects same; aspects near ] in
        Asked { round; instead_of = before })

let take_back store ~design ~round ~why ~who ~now =
  Store.write store (fun db ->
      let* found = find db ~design round in
      let+ () = match found with
        | Some { state = Open; _ } -> say_that_it_is_taken_back db ~design ~round ~why ~who ~now
        | Some { state = Taken_back _ | Ended _; _ } | None -> Ok () in
      found)

let finish store (round : t) ending ~now =
  let answer, draft, because, words, who, at = match ending with
    | Withdrawn why -> withdrawn, None, [], why, None, now
    | Reached_nobody why -> reached_nobody, None, [], why, None, now
    | Answered { said; because; words; who; at } ->
      let draft = match said with
        | This n -> Some n
        | Alike | None_of_them | In_words -> None in
      said_text said, draft, because, words, who, at in
  Store.write store (fun db ->
      Store.add db "INSERT INTO picks(design, round, answer, draft, because, words, who, at) \
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (design, round) DO NOTHING"
        [ Store.text round.design; Store.number round.round; Store.text answer; Store.number_or_null draft;
          aspects because; Store.text words; Store.text_or_null who; Store.real at ])

(* -- What people took. -- *)

type choice = { round : int; who : string option; at : float }

let choice db ~design n =
  Store.first db "SELECT round, who, at FROM picks WHERE design = ? AND answer = ? AND draft = ? \
                  ORDER BY round DESC LIMIT 1"
    [ Store.text design; Store.text (said_text (This n)); Store.number n ] (fun row ->
      let* round = Store.number_at row 0 in
      let* who = Store.text_or_null_at row 1 in
      let+ at = Store.real_at row 2 in
      { round; who; at })
