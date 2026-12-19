type value = One of string | Many of string list

type t =
  | Twilio_call of (string * value) list
  | Form_call of (string * value) list
  | Json of Yojson.Safe.t
  | Text of string
  | Query_poke of (string * value) list
  | Poke

let form_media_type = "application/x-www-form-urlencoded"

let hex_digit = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false

(* _unquote_impl on one ASCII run: %XX with two hex digits becomes the
   byte; any other % stays. *)
let percent_decode run =
  let buffer = Buffer.create (String.length run) in
  let length = String.length run in
  let rec go index =
    if index < length then
      if Char.equal run.[index] '%' && index + 2 < length && hex_digit run.[index + 1] && hex_digit run.[index + 2]
      then begin
        Buffer.add_char buffer (Char.chr (int_of_string ("0x" ^ String.sub run (index + 1) 2)));
        go (index + 3)
      end
      else begin
        Buffer.add_char buffer run.[index];
        go (index + 1)
      end in
  go 0;
  Buffer.contents buffer

(* unquote_plus on UTF-8 text: + is a space; then, when a % is left, each
   maximal run of ASCII is percent-decoded and read as UTF-8 with U+FFFD,
   on its own, and the non-ASCII text between runs is kept. *)
let unquote_plus text =
  let text = String.map (fun byte -> if Char.equal byte '+' then ' ' else byte) text in
  if not (String.contains text '%') then text
  else begin
    let length = String.length text in
    let ascii index = Char.code text.[index] < 0x80 in
    let rec runs start index parts =
      if index = length then List.rev (part start index parts)
      else if index > start && ascii index <> ascii start then runs index index (part start index parts)
      else runs start (index + 1) parts
    and part start stop parts =
      if stop = start then parts
      else
        let run = String.sub text start (stop - start) in
        (if ascii start then Signal_text.decode_replace (percent_decode run) else run) :: parts in
    String.concat "" (runs 0 0 [])
  end

module Names = Map.Make (String)

(* parse_qs(text): blank values dropped; names in the order they first
   appear, through a map so many names cost no more than their count. *)
let parse_qs text =
  let pairs =
    List.filter_map
      (fun field ->
         match String.index_opt field '=' with
         | None -> None
         | Some at ->
           let value = String.sub field (at + 1) (String.length field - at - 1) in
           if String.length value = 0 then None else Some (unquote_plus (String.sub field 0 at), unquote_plus value))
      (String.split_on_char '&' text) in
  let order, values =
    List.fold_left
      (fun (order, values) (name, value) ->
         match Names.find_opt name values with
         | Some seen -> (order, Names.add name (value :: seen) values)
         | None -> (name :: order, Names.add name [ value ] values))
      ([], Names.empty) pairs in
  List.rev_map
    (fun name ->
       match List.rev (Names.find name values) with
       | [ value ] -> (name, One value)
       | ([] | _ :: _ :: _) as many -> (name, Many many))
    order

let decode ~content_type ~query body =
  let before_parameters =
    match String.index_opt content_type ';' with
    | Some at -> String.sub content_type 0 at
    | None -> content_type in
  (* The text is ISO-8859-1, and str.lower() turns none of its non-ASCII
     characters into ASCII, so lowercasing ASCII decides the same match. *)
  let media_type = String.lowercase_ascii (Signal_text.strip (Signal_text.of_latin1 before_parameters)) in
  if String.equal media_type form_media_type then begin
    let form = parse_qs (Signal_text.decode_replace body) in
    if List.exists (fun (name, _) -> String.equal name "CallSid" || String.equal name "SmsSid") form then Twilio_call form
    else Form_call form
  end
  else begin
    let text = Signal_text.strip (Signal_text.decode_replace body) in
    if String.length text > 0 then match Signal_json.of_string text with Ok value -> Json value | Error _ -> Text text
    else if String.length query > 0 then Query_poke (parse_qs (Signal_text.of_latin1 query))
    else Poke
  end

let value_json = function
  | One value -> `String value
  | Many values -> `List (List.map (fun value -> `String value) values)

let form_json form = `Assoc (List.map (fun (name, value) -> (name, value_json value)) form)

let fields = function
  | Twilio_call form -> [ ("format", `String "twilio_call"); ("fields", form_json form) ]
  | Form_call form -> [ ("format", `String "form_call"); ("fields", form_json form) ]
  | Json value -> [ ("format", `String "json"); ("data", value) ]
  | Text text -> [ ("format", `String "text"); ("text", `String text) ]
  | Query_poke params -> [ ("format", `String "query_poke"); ("params", form_json params) ]
  | Poke -> [ ("format", `String "poke"); ("trigger", `String "manual") ]

let signal ~path decoded =
  (Signal_kind.Call_poke, ("method", `String "POST") :: ("path", `String (Signal_text.of_latin1 path)) :: fields decoded)
