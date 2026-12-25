module Say = Masc_tui_core.Say

type refusal =
  | Left_over of string
  | Expected of { expected : Say.t; got : string }

type 'a reader = string option -> ('a, refusal) result

let first_word text =
  let len = String.length text in
  let rec word_end i =
    if i >= len then len
    else match text.[i] with ' ' | '\t' | '\n' | '\r' -> i | _ -> word_end (i + 1)
  in
  let stop = word_end 0 in
  let rest = String.trim (String.sub text stop (len - stop)) in
  (String.sub text 0 stop, if String.equal rest "" then None else Some rest)

let rec split n text =
  if n <= 1 then [ text ]
  else
    match first_word text with
    | word, None -> [ word ]
    | word, Some rest -> word :: split (n - 1) rest

let pieces n arg = Option.fold arg ~none:[] ~some:(split n)

let expected usage arg =
  Error (Expected { expected = usage; got = Option.value arg ~default:"" })

let nothing value = function
  | None -> Ok value
  | Some text -> Error (Left_over text)

let word usage make arg =
  match pieces 2 arg with
  | [] -> expected usage arg
  | [ word ] -> Ok (make word)
  | _ :: left_over :: _ -> Error (Left_over left_over)

let word_and_rest usage make arg =
  match Option.map first_word arg with
  | None -> expected usage arg
  | Some (word, rest) -> Ok (make word rest)

let text usage make = function
  | None -> expected usage None
  | Some text -> Ok (make text)

let one_of names make arg =
  match Option.map String.lowercase_ascii arg with
  | Some name when List.mem name names -> Ok (make name)
  | Some _ | None -> expected (Say.literal (String.concat " | " names)) arg
