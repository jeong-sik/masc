type broadcast =
  | Here
  | Channel_members
  | Everyone

type piece =
  | Text of string
  | User_mention of
      { user_id : string
      ; label : string option
      ; raw : string
      }
  | Channel_mention of
      { channel_id : string
      ; label : string option
      ; raw : string
      }
  | Usergroup_mention of
      { usergroup_id : string
      ; label : string option
      ; raw : string
      }
  | Broadcast of broadcast
  | Date of { fallback : string }
  | Link of
      { url : string
      ; label : string option
      }
  | Unknown_special of string

let starts_at s i prefix =
  let n = String.length prefix in
  i + n <= String.length s && String.equal (String.sub s i n) prefix

(* Slack encodes exactly these three characters in text; any other [&] is a
   literal ampersand. *)
let decode_entities s =
  if not (String.contains s '&') then s
  else begin
    let len = String.length s in
    let b = Buffer.create len in
    let rec go i =
      if i < len then
        if s.[i] <> '&' then begin
          Buffer.add_char b s.[i];
          go (i + 1)
        end
        else if starts_at s i "&amp;" then begin
          Buffer.add_char b '&';
          go (i + 5)
        end
        else if starts_at s i "&lt;" then begin
          Buffer.add_char b '<';
          go (i + 4)
        end
        else if starts_at s i "&gt;" then begin
          Buffer.add_char b '>';
          go (i + 4)
        end
        else begin
          Buffer.add_char b '&';
          go (i + 1)
        end
    in
    go 0;
    Buffer.contents b
  end

let escape s =
  let b = Buffer.create (String.length s) in
  String.iter
    (function
      | '&' -> Buffer.add_string b "&amp;"
      | '<' -> Buffer.add_string b "&lt;"
      | '>' -> Buffer.add_string b "&gt;"
      | c -> Buffer.add_char b c)
    s;
  Buffer.contents b

let without_mentions s =
  if not (String.contains s '<') then s
  else
    let last = String.length s - 1 in
    let b = Buffer.create (String.length s) in
    String.iteri
      (fun i c ->
        match c with
        | '<' when i < last && (s.[i + 1] = '@' || s.[i + 1] = '!') ->
          Buffer.add_string b "&lt;"
        | c -> Buffer.add_char b c)
      s;
    Buffer.contents b

let is_id_char c = (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
let is_id s = (not (String.equal s "")) && String.for_all is_id_char s
let prefixed_id prefixes s = String.length s >= 2 && String.contains prefixes s.[0] && is_id s
let valid_user_id = prefixed_id "UW"
let valid_subteam_id = prefixed_id "S"
let valid_channel_id = prefixed_id "CDG"
let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false

let non_blank = function
  | Some s when not (String.equal (String.trim s) "") -> Some s
  | Some _ | None -> None

(* The target before the first [|], and the label after it, if any. *)
let split_label inner =
  match String.index_opt inner '|' with
  | None -> (inner, None)
  | Some k -> (String.sub inner 0 k, Some (String.sub inner (k + 1) (String.length inner - k - 1)))

let decoded_label label = Option.map decode_entities (non_blank label)

let user_mention ~raw rest =
  let user_id, label = split_label rest in
  match label with
  | Some written when String.equal (String.trim written) "" -> None
  | Some _ | None ->
    if valid_user_id user_id then
      Some (User_mention { user_id; label = Option.map decode_entities label; raw })
    else None

let special ~raw rest =
  let name, label = split_label rest in
  match name with
  | "here" -> Broadcast Here
  | "channel" -> Broadcast Channel_members
  | "everyone" -> Broadcast Everyone
  | _ -> (
    match String.split_on_char '^' name with
    | [ "subteam"; usergroup_id ] when is_id usergroup_id ->
      Usergroup_mention { usergroup_id; label = decoded_label label; raw }
    | "date" :: _ :: _ -> (
      match decoded_label label with
      | Some fallback -> Date { fallback }
      | None -> Unknown_special raw)
    | _ -> Unknown_special raw)

(* What the escape between [<] and [>] is; [None] when it is no escape and the
   [<] is plain text. *)
let escape_of ~raw inner =
  let len = String.length inner in
  if len = 0 then None
  else
    let rest = String.sub inner 1 (len - 1) in
    match inner.[0] with
    | '@' -> user_mention ~raw rest
    | '#' ->
      let channel_id, label = split_label rest in
      if is_id channel_id then
        Some (Channel_mention { channel_id; label = decoded_label label; raw })
      else None
    | '!' -> Some (special ~raw rest)
    | _ ->
      let url, label = split_label inner in
      if String.equal url "" || String.exists is_space url then None
      else Some (Link { url = decode_entities url; label = decoded_label label })

(* The [>] that closes the escape opened just before [from], or [None] when
   another [<] or the end comes first. Escapes never hold a raw [<], so
   stopping there keeps the whole scan linear. *)
let rec close_of text from =
  if from >= String.length text then None
  else
    match text.[from] with
    | '>' -> Some from
    | '<' -> None
    | _ -> close_of text (from + 1)

let pieces text =
  let len = String.length text in
  let run = Buffer.create len in
  let acc = ref [] in
  let flush () =
    if Buffer.length run > 0 then begin
      acc := Text (decode_entities (Buffer.contents run)) :: !acc;
      Buffer.clear run
    end
  in
  let plain_char i =
    Buffer.add_char run text.[i];
    i + 1
  in
  let rec loop i =
    if i < len then
      if text.[i] <> '<' then loop (plain_char i)
      else
        match close_of text (i + 1) with
        | None -> loop (plain_char i)
        | Some close -> (
          let raw = String.sub text i (close - i + 1) in
          match escape_of ~raw (String.sub text (i + 1) (close - i - 1)) with
          | None -> loop (plain_char i)
          | Some piece ->
            flush ();
            acc := piece :: !acc;
            loop (close + 1))
  in
  loop 0;
  flush ();
  List.rev !acc

let user_ids text =
  let seen = Hashtbl.create 8 in
  List.filter_map
    (function
      | User_mention { user_id; _ } when not (Hashtbl.mem seen user_id) ->
        Hashtbl.replace seen user_id ();
        Some user_id
      | User_mention _ | Text _ | Channel_mention _ | Usergroup_mention _ | Broadcast _
      | Date _ | Link _ | Unknown_special _ ->
        None)
    (pieces text)

let broadcast_text = function
  | Here -> "@here"
  | Channel_members -> "@channel"
  | Everyone -> "@everyone"

let markdown_link ~url ~label =
  match label with
  | Some label when not (String.equal label url) -> Printf.sprintf "[%s](%s)" label url
  | Some _ | None -> url

let render ~user ~channel ~usergroup text =
  pieces text
  |> List.map (function
    | Text plain -> plain
    | User_mention { user_id; label; raw } -> (
      match user ~user_id ~label with
      | Some name -> "@" ^ name
      | None -> raw)
    | Channel_mention { label = Some name; _ } -> "#" ^ name
    | Channel_mention { label = None; channel_id; raw } -> (
      match channel ~channel_id with
      | Some name -> "#" ^ name
      | None -> raw)
    | Usergroup_mention { label = Some name; _ } -> name
    | Usergroup_mention { label = None; usergroup_id; raw } -> (
      match usergroup ~usergroup_id with
      | Some handle -> "@" ^ handle
      | None -> raw)
    | Broadcast range -> broadcast_text range
    | Date { fallback } -> fallback
    | Link { url; label } -> markdown_link ~url ~label
    | Unknown_special raw -> raw)
  |> String.concat ""
