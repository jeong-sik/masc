open Masc_tui_core

type tense = Will | Did

let fall tense ~is_many =
  match tense with
  | Will -> Say.make ~ko:"줄어듭니다" ~en:(if is_many then "drop" else "drops")
  | Did -> Say.make ~ko:"줄었습니다" ~en:"dropped"

let is_told ~from ~to_ =
  to_ < from && not (String.equal (Models_words.tokens from) (Models_words.tokens to_))

let sizes ~from ~to_ =
  Say.make
    ~ko:(Printf.sprintf "%s에서 %s" (Models_words.tokens from) (Models_words.to_tokens to_))
    ~en:(Printf.sprintf "from %s to %s" (Models_words.tokens from) (Models_words.tokens to_))

let says tense ~(who : Say.t) ~from to_ =
  let fall = fall tense ~is_many:false in
  let sizes =
    match from with
    | Some from -> sizes ~from ~to_
    | None -> Say.make ~ko:(Models_words.to_tokens to_) ~en:("to " ^ Models_words.tokens to_)
  in
  Say.make
    ~ko:(Printf.sprintf "%s의 컨텍스트가 %s %s." who.ko sizes.ko fall.ko)
    ~en:(Printf.sprintf "%s %s %s of context." who.en fall.en sizes.en)
