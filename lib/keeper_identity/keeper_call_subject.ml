(* See keeper_call_subject.mli for what a declared table means. *)

type piece =
  | Literal of string
  | Argument of string

type declared = {
  kind : string;
  naming : piece list;
  address : piece list option;
  unreadable : bool;
}

type refusal = { field : string; expected : string }

type t = {
  label : string;
  id : string;
  url : string option;
  opaque : bool;
}

let brace_rule = "text whose {names} are closed, not empty and hold no brace"

(* The pieces of a text with {names}, [None] when a brace is left open, closes
   with none open, opens inside a name or holds no name. *)
let pieces text =
  let length = String.length text in
  let literal ~from ~until pieces =
    if until > from then Literal (String.sub text from (until - from)) :: pieces else pieces
  in
  let rec outside ~from at pieces =
    if at >= length then Some (List.rev (literal ~from ~until:at pieces))
    else if Char.equal text.[at] '{' then
      inside ~from:(at + 1) (at + 1) (literal ~from ~until:at pieces)
    else if Char.equal text.[at] '}' then None
    else outside ~from (at + 1) pieces
  and inside ~from at pieces =
    if at >= length || Char.equal text.[at] '{' then None
    else if Char.equal text.[at] '}' then
      if at = from then None
      else
        outside ~from:(at + 1) (at + 1) (Argument (String.sub text from (at - from)) :: pieces)
    else inside ~from (at + 1) pieces
  in
  outside ~from:0 0 []

let names pieces =
  List.filter_map (function Argument name -> Some name | Literal _ -> None) pieces

let https = "https://"

(* The declaration names the host in full, up to the [/] after it. *)
let host_is_written = function
  | Literal text :: _ when String.starts_with ~prefix:https text ->
    let host = String.length https in
    (match String.index_from_opt text host '/' with
     | Some slash -> slash > host
     | None -> false)
  | (Literal _ | Argument _) :: _ | [] -> false

let declare ~label ~id ~url ~opaque =
  let refuse field expected = Error { field; expected } in
  match pieces id with
  | None -> refuse "id" brace_rule
  | Some naming ->
    let named = names naming in
    let declared address = Ok { kind = label; naming; address; unreadable = opaque } in
    if List.is_empty named then refuse "id" "text with at least one {name} of an argument"
    else
      (match Option.map pieces url with
       | None -> declared None
       | Some None -> refuse "url" brace_rule
       | Some (Some address) ->
         if not (host_is_written address) then
           refuse "url" "an https:// address whose host is written out, with a / after it"
         else if List.exists (fun name -> not (List.mem name named)) (names address) then
           refuse "url" "an address that holds only {names} the id holds"
         else declared (Some address))

(* What an argument says inside an id. A blank text names nothing, and one with
   a line break is prose, not a name. *)
let value_of = function
  | `String text
    when String.trim text <> ""
         && String.for_all (fun c -> not (Char.Ascii.is_control c)) text ->
    Some text
  | `Int number -> Some (string_of_int number)
  | `Intlit number -> Some number
  | `String _ | `Null | `Bool _ | `Float _ | `Assoc _ | `List _ -> None

let fill ~value pieces =
  let rec go filled = function
    | [] -> Some (String.concat "" (List.rev filled))
    | Literal text :: rest -> go (text :: filled) rest
    | Argument name :: rest ->
      (match value name with
       | Some text -> go (text :: filled) rest
       | None -> None)
  in
  go [] pieces

let of_arguments declared (arguments : Yojson.Safe.t) =
  match arguments with
  | `Assoc fields ->
    let value name = Option.bind (List.assoc_opt name fields) value_of in
    let encoded name = Option.map (Uri.pct_encode ~component:`Generic) (value name) in
    List.filter_map
      (fun one ->
        Option.map
          (fun id ->
            { label = one.kind
            ; id
            ; url = Option.bind one.address (fill ~value:encoded)
            ; opaque = one.unreadable
            })
          (fill ~value one.naming))
      declared
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
