module S = Mcp_protocol.Mcp_types

let most = 12_000

type long = { title : string option; text : string; from : int; call : int -> string }
type part = Lines of string list | Long of long
type picture = { webp : string; instead : string }
type file = { called : string; media : string; bytes : string; instead : string }
type answer = { parts : part list; pictures : picture list; files : file list }

let only parts = { parts; pictures = []; files = [] }
let lines lines = only [ Lines lines ]

let cut_at most text =
  let more = " …" in
  if String.length text <= most then text
  else String_util.utf8_prefix ~max_bytes:(most - String.length more) text ^ more

let longest_line = 400
let clipped = cut_at longest_line

let most_named = 20

let some names =
  let more = List.length names - most_named in
  String.concat ", " (List.take most_named names) ^ if more > 0 then Printf.sprintf " and %d more" more else ""

let lines_before at text =
  String.fold_left (fun lines letter -> if Char.equal letter '\n' then lines + 1 else lines) 0 (String.sub text 0 at)

let items title lines ~from ~call = match lines with
  | [] -> []
  | _ :: _ ->
    let text = String.concat "\n" lines in
    [ Long { title = Some title; text; from = 0; call = (fun at -> call (from + lines_before at text)) } ]

let pictured = function
  | [] -> []
  | frames -> [ Printf.sprintf "Pictured: %s." (String.concat ", " frames) ]

type refusal = Wrong of string | Down of string

let for_the_operator = "Only the operator can mend that, so tell them."
let only_the_operator why = Down (Printf.sprintf "%s %s" why for_the_operator)

let call tool arguments = tool ^ " " ^ Yojson.Safe.to_string (`Assoc arguments)

(* -- One text. -- *)

let bytes lines = List.fold_left (fun all line -> all + String.length line + 1) 0 lines

let read_on long ~left ~next = Printf.sprintf "%d more bytes: %s" left (long.call next)

(* No place in the text has a longer number. *)
let widest long =
  let whole = String.length long.text in
  read_on long ~left:whole ~next:whole

(* A few letters of a text help nobody. *)
let worth_a_beginning = 200

(* As many whole lines as there is room for, and the byte after them. Of a line
   that is longer than the room, what finds room. *)
let cut { text; from; _ } room =
  if room < worth_a_beginning then [], from
  else
    let shown = String_util.utf8_prefix ~max_bytes:room (String.sub text from (String.length text - from)) in
    match String.rindex_opt shown '\n' with
    | Some at when at > 0 -> [ String.sub shown 0 at ], from + at + 1
    | Some _ | None -> [ shown ], from + String.length shown

(* Every long text says at least where it can be read. What is to spare after
   that goes to the first one, then to the next. *)
let fill parts =
  let least = function
    | Lines lines -> lines
    | Long long -> Option.to_list long.title @ [ widest long ] in
  let put (written, spare) = function
    | Lines lines -> lines :: written, spare
    | Long long ->
      let title = Option.to_list long.title and rest = String.length long.text - long.from in
      let left = spare + bytes [ widest long ] - (rest + 1) in
      if left >= 0 then (title @ [ String.sub long.text long.from rest ]) :: written, left
      else
        let shown, next = cut long (spare - 1) in
        (title @ shown @ [ read_on long ~left:(String.length long.text - next) ~next ]) :: written,
        spare - bytes shown in
  let written, (_ : int) = List.fold_left put ([], most - bytes (List.concat_map least parts)) parts in
  cut_at most (String.concat "\n" (List.concat (List.rev written)))

let one_text title text ~from ~call =
  let whole = String.length text in
  if from > whole then
    Error (Wrong (Printf.sprintf "%s: it has %d bytes, and %d is behind its end." title whole from))
  else
    let from = String_util.utf8_char_boundary text from in
    let title = if from = 0 then title ^ ":" else Printf.sprintf "%s, from byte %d:" title from in
    Ok (only [ Long { title = Some title; text; from; call } ])

(* -- The result of the call. -- *)

let webp { webp; instead = _ } =
  S.ImageContent { type_ = "image"; data = Base64.encode_string webp; mime_type = "image/webp"; annotations = None }

(* The host keeps it and gives the Keeper its name, and the bytes go no further. *)
let attached { called; media; bytes; instead = _ } =
  S.ResourceContent {
    type_ = "resource"; annotations = None;
    resource = { uri = "file:///" ^ called; mime_type = Some media; text = None;
                 blob = Some (Base64.encode_string bytes) } }

let told { parts; pictures; files } instead : S.tool_result =
  let text = S.TextContent { type_ = "text"; text = fill (parts @ [ Lines instead ]); annotations = None } in
  { content = (text :: List.map webp pictures) @ List.map attached files;
    is_error = Some false; structured_content = None; _meta = None }

let refused class_ why =
  Lane_worker_reply.text ~is_error:true (cut_at most why)
    ~meta:(Lane_addon_tool_result.of_failure class_ Tool_result.Proven_pre_effect)

let result ?id ~max_reply_bytes = function
  | Error (Wrong why) -> refused Tool_result.Workflow_rejection why
  | Error (Down why) -> refused Tool_result.Runtime_failure why
  | Ok answer ->
    let rec that_fits answer instead =
      let result = told answer instead in
      if Lane_worker_reply.bytes ?id result <= max_reply_bytes then result
      else match List.rev answer.pictures, List.rev answer.files with
        | last :: before, _ -> that_fits { answer with pictures = List.rev before } (last.instead :: instead)
        | [], last :: before -> that_fits { answer with files = List.rev before } (last.instead :: instead)
        | [], [] -> result in
    that_fits answer []

let observed : (Yojson.Safe.t, string) result -> S.tool_result = function
  | Ok output -> { content = []; is_error = Some false; structured_content = Some output; _meta = None }
  | Error why -> Lane_worker_reply.text ~is_error:true why
