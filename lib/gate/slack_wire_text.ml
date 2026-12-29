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

(* Both grammars use the same token boundaries. Malformed candidates
   remain in the next plain run. [decode] sees just the bracket contents. *)
let fold_brackets ~decode f init text =
  let rec next acc pos =
    match String.index_from_opt text pos '<' with
    | None -> acc
    | Some start ->
      match close_of text (start + 1) with
      | None -> next acc (start + 1)
      | Some last ->
        let stop = last + 1 in
        match decode (start + 1) last with
        | None -> next acc stop
        | Some item -> next (f acc ~start ~stop item) stop
  in
  next init 0

(* Authored prose has a narrower grammar than received wire text. A live
   word boundary cannot split a group label or smuggle another escape. *)
let fold_direct_mentions f init text =
  let label_char c =
    let n = Char.code c in
    n > 0x20 && n <> 0x7f && c <> '&' && c <> '|' in
  let group = "!subteam^" in
  let direct first last =
    let len = last - first in
    if len > 1 && text.[first] = '@' then
      let id = String.sub text (first + 1) (len - 1) in
      if valid_user_id id then Some id else None
    else if len > String.length group
         && String.equal (String.sub text first (String.length group)) group then
      let id, label = split_label (String.sub text (first + String.length group)
          (len - String.length group)) in
      let valid s = s <> "" && String.for_all label_char s in
      if valid_subteam_id id && Option.fold ~none:true ~some:valid label
      then Some id else None
    else None
  in
  fold_brackets ~decode:direct f init text

let fold_wire f init text =
  let decode first last =
    let raw = String.sub text (first - 1) (last - first + 2) in
    escape_of ~raw (String.sub text first (last - first)) in
  fold_brackets ~decode f init text

let pieces text =
  let length = String.length text in
  let plain first stop acc =
    if first = stop then acc
    else
      let run = if first = 0 && stop = length then text
        else String.sub text first (stop - first) in
      Text (decode_entities run) :: acc in
  let add (first, acc) ~start ~stop piece =
    stop, piece :: plain first start acc in
  let first, acc = fold_wire add (0, []) text in
  List.rev (plain first length acc)

let iter_escapes visit text =
  fold_wire (fun () ~start:_ ~stop:_ item -> visit item) () text

let mentioned_ids text =
  let users = ref [] and groups = ref [] in
  let seen = lazy (Hashtbl.create 8) in
  let add list id =
    let seen = Lazy.force seen in
    if not (Hashtbl.mem seen id) then (
      Hashtbl.add seen id ();
      list := id :: !list)
  in
  iter_escapes (function
    | User_mention {user_id; _} -> add users user_id
    | Usergroup_mention {usergroup_id; _} when valid_subteam_id usergroup_id ->
      add groups usergroup_id
    | Usergroup_mention _ | Text _ | Channel_mention _ | Broadcast _
    | Date _ | Link _ | Unknown_special _ -> ()) text;
  List.rev !users, List.rev !groups

let user_ids text = fst (mentioned_ids text)

let broadcast_text = function
  | Here -> "@here"
  | Channel_members -> "@channel"
  | Everyone -> "@everyone"

let web_link ?(https_only = false) raw =
  match Url_text.read_as_written raw with
  | None -> None
  | Some uri ->
  match Uri.scheme uri, Uri.host uri, Uri.userinfo uri with
  | Some (("https" | "http") as scheme), Some host, None
    when (not https_only || scheme = "https") && host <> "" && not (String.exists (function
      | '<' | '>' | '\\' | '\127' -> true | c -> c <= ' ') raw) -> Some raw
  | _ -> None

let markdown_link ~url ~label =
  match label with
  | Some label when not (String.equal label url) -> Printf.sprintf "[%s](%s)" label url
  | Some _ | None -> url

let render ~user ~channel ~usergroup text =
  if not (String.contains text '<') then decode_entities text
  else pieces text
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
