(* The worker of masc.design_studio_worker as the host calls it, for the tests
   of its calls. *)

open Design_studio_worker
open Design_studio_played

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let has text part = Alcotest.(check bool) part true (String_util.contains_substring text part)

(* -- Files, as the engine packs them. Nobody here reads the sums of the blocks. -- *)

let block = 512

let tar files =
  let filled text length = text ^ String.make (length - String.length text) '\000' in
  let file (path, bytes) =
    let size = String.length bytes in
    String.concat "" [
      filled path 124; filled (Printf.sprintf "%011o" size) 32; filled "0" 101; filled "ustar" 255;
      filled bytes ((size + block - 1) / block * block) ] in
  String.concat "" (List.map file files) ^ String.make (2 * block) '\000'

let lost place what outcome say =
  `Assoc [ "in", string place; "what", string what; "outcome", string outcome; "say", string say ]

let packed ?(story = []) ?(version = "1.0.0") design files =
  let size (path, bytes) =
    path, `Assoc [ "sha256", string (Bytes.name bytes); "bytes", `Int (String.length bytes) ] in
  let about = `Assoc [
      "name", string design; "version", string version; "story", `List (List.map string story);
      "files", `Assoc (List.map size files);
      "lost", `List [ lost "tokens.json" "ink" "frozen" "it stands alone" ] ] in
  tar (List.map (fun (path, bytes) -> design ^ "/" ^ path, bytes)
         (files @ [ "release.json", Yojson.Safe.to_string about ]))

(* -- An engine that knows as much as these tests need. -- *)

let text_of = function `String text -> text | _ -> Alcotest.fail "not a text"
let list_of = function `List list -> list | _ -> Alcotest.fail "not a list"

let line written : Yojson.Safe.t =
  let read key sort = `Assoc [ "key", string key; "sort", string sort; "needs", `List []; "text", string written ] in
  match String.split_on_char ' ' written with
  | "keep" :: what :: _ -> read ("keep " ^ what) "keep"
  | name :: "=" :: _ -> read name "colour"
  | _ -> `Null

let reads text answer = match List.map line (String.split_on_char '\n' text) with
  | lines when List.mem `Null lines -> Refuses "unreadable"
  | lines -> Answers (answer lines)

let swapped sheet edit = Option.bind sheet (fun sheet ->
    let old = text_of (get "old" edit) and new_ = text_of (get "new" edit) in
    if String_util.contains_substring sheet old then Some (String_util.replace_substring ~needle:old ~by:new_ sheet)
    else None)

(* A page stands before its size, as in menu 390. *)
let size_of frame = match String.split_on_char ' ' frame with
  | page :: (_ :: _ as size) when page.[0] > '9' -> String.concat " " size
  | _ -> frame

let sheet_with pages =
  String.concat "" (List.map (fun (name, words) -> Printf.sprintf "<main data-page=\"%s\">%s</main>" name words) pages)

let pages_of sheet =
  let rec named = function
    | before :: name :: more when String.ends_with ~suffix:"data-page=" before -> name :: named more
    | _ :: more -> named more
    | [] -> [] in
  named (String.split_on_char '"' sheet)

let knows ~kept ~drawn { ask; question; _ } =
  let field key = get key question in
  let sheet_of json = ok (Bytes.get kept (text_of (get "sheet" json))) in
  match ask with
  | "frames" ->
    let frame name : Yojson.Safe.t = `Assoc [ "name", string name; "size", string (size_of name) ] in
    Answers (`Assoc [ "frames", `List (List.map (fun name -> frame (text_of name)) (list_of (field "frames"))) ])
  | "pages" ->
    let sheet = sheet_of question in
    let files = match pages_of sheet with
      | [] -> if String.equal sheet "" then [] else [ "page.html" ]
      | pages -> List.map (fun name -> name ^ ".html") pages in
    Answers (`Assoc [ "files", `List (List.map string files) ])
  | "read" -> reads (text_of (field "text")) (fun lines -> `Assoc [ "name", string "bread"; "lines", `List lines ])
  | "changes" ->
    reads (text_of (field "text")) (fun lines ->
        `Assoc [ "changes", `List (List.map (fun line : Yojson.Safe.t -> `Assoc [ "set", line ]) lines) ])
  | "edit" ->
    (match List.fold_left swapped (Some (sheet_of question)) (list_of (field "edits")) with
     | None -> Refuses "not_applied"
     | Some sheet ->
       Answers (`Assoc [ "sheet", string sheet; "parts", `List []; "marks", `List []; "edited", `List [] ]))
  | "fonts" -> Answers (`Assoc [ "missing", `List [] ])
  | "draw" ->
    let page = sheet_of (field "draft") in
    Answers (drawing drawn page ~pages:(pages_of page) (List.map text_of (list_of (field "frames"))))
  | "differ" -> Answers (`Assoc [ "changes", `List []; "same", `List [] ])
  | "element" -> Answers (`Assoc [ "text", string "<h1>빵</h1>" ])
  | "place" -> Answers (`Assoc [ "mark", string "e1"; "say", string "h1" ])
  | "look" | "beside" ->
    let picture = string (ok (Bytes.put drawn "a picture")) in
    Answers (`Assoc ([ "picture", picture; "width", `Int 390; "height", `Int 865 ]
                     @ if ask = "look" then [ "say", `List [ string "the whole page" ] ] else []))
  | "carry" ->
    let named key = text_of (field key) in
    let file page =
      let name = match get "name" page with `String name -> name | _ -> "page" in
      name ^ ".html", ok (Bytes.get drawn (text_of (get "page" page))) in
    let files = List.map file (list_of (field "pages")) in
    let story = List.map text_of (list_of (field "story")) in
    let tar = packed (named "name") files ~version:(named "version") ~story in
    Answers (`Assoc [ "tar", string (ok (Bytes.put drawn tar)); "bytes", `Int (String.length tar);
                      "files", `List []; "lost", `List [] ])
  | "lift" when field "from" = string "picture" ->
    Answers (`Assoc [ "say", `List [ string "For paper: #f3ead9" ]; "lost", `List [] ])
  | "lift" ->
    let itself = "sheet", string (ok (Bytes.get kept (text_of (field "bytes")))) in
    Answers (`Assoc ([ "foundation", string "paper = #fff\nink = #000"; "say", `List [ string "It has two colours." ];
                       "lost", `List [ lost "the styles" "--gone" "dropped" "nothing has it" ] ]
                     @ if field "from" = string "page" then [ itself ] else []))
  | _ -> Refuses "bad_question"

(* -- One run of the worker. -- *)

type run = { clock : clock; played : t; kit : Kit.t; worker : State.t }

let start ~sw ?(max_reply_bytes = 1_000_000) ?(begins = Design_studio_played.start) ?shared folder =
  let inside name = Bytes.create (Filename.concat folder name) in
  let clock = clock () and played = create (knows ~kept:(inside "kept") ~drawn:(inside "drawn")) in
  let kit = Kit.create ~sw ~state:folder ~folder:shared ~browser:None ~start:(begins played)
      ~now:(fun () -> clock.time) ~chance:(Fun.const 0) ~sleep:(sleep clock) in
  { clock; played; kit = kit (); worker = State.create kit ~guide:"how to write a page" ~max_reply_bytes }

type told = { text : string; pictures : string list; files : (string * string) list; refused : bool }

let call ?(keeper = "bakery") run tool arguments =
  let asked = Lane_addon_call_context.to_json ~tool ~arguments:(`Assoc arguments) ~principal:(Keeper keeper) in
  let result = State.answer run.worker Lane_addon_call_context.tool_name (Some asked) in
  let texts, beside = List.partition_map (function
      | Mcp_protocol.Mcp_types.TextContent { text; _ } -> Either.Left text
      | ImageContent { data; _ } -> Right (Either.Left (Base64.decode_exn data))
      | ResourceContent { resource = { uri; blob = Some blob; _ }; _ } -> Right (Right (uri, Base64.decode_exn blob))
      | _ -> Alcotest.fail "neither a text, nor a picture, nor a file") result.content in
  let pictures, files = List.partition_map Fun.id beside in
  { text = String.concat "\n" texts; pictures; files; refused = result.is_error = Some true }

let observed run =
  let nothing = [ "sources", `List [] ] in
  State.answer run.worker Ports.observe (Some (`Assoc (("binding", `Assoc nothing) :: nothing)))

(* What the host gets from a tool of its own. [None]: a failure. *)
let structured (result : Mcp_protocol.Mcp_types.tool_result) = match result.is_error, result.structured_content with
  | Some false, Some answer -> Some answer
  | (Some _ | None), (Some _ | None) -> None

let drafts run = ok (Store.read run.kit.store (fun db -> Drafts.of_design db "slow-bread"))
let kept run = List.map (fun (draft : Drafts.t) -> draft.n) (drafts run)
let asks run ask = List.exists (fun asked -> String.equal asked.ask ask) run.played.heard

(* A call that is not answered before its ten seconds are over. *)
let after_ten_seconds ~sw run ?keeper tool arguments =
  let answer = later ~sw (fun () -> call run ?keeper tool arguments) in
  pass run.clock 9.;
  Alcotest.(check bool) "it waits" true (Option.is_none (answer ()));
  pass run.clock 1.;
  match answer () with
  | Some told -> told
  | None -> Alcotest.fail "it waits for ever"

let holding ask run =
  let knows = run.played.reply in
  run.played.reply <- (fun asked -> if String.equal asked.ask ask then Waits else knows asked)

(* The engine answers what it was asked last of this kind, and nobody waits at that moment. *)
let goes_on ?ask folder run =
  let asked = match ask with
    | None -> last run.played
    | Some ask -> List.find (fun asked -> String.equal asked.ask ask) run.played.heard in
  (match knows ~kept:run.kit.kept ~drawn:(Bytes.create (Filename.concat folder "drawn")) asked with
   | Answers answer -> answers run.played asked.id answer
   | Refuses _ | Waits -> Alcotest.fail "it knows no answer");
  settle ()

let page = "<h1>느린빵</h1>"
let foundation = "paper = #fff\nink = #000\nkeep sizes <= 4"
let first = [ "design", string "slow-bread"; "brief", string "동네 빵집 첫 화면"; "page", string page;
              "foundation", string foundation ]
let edit ?(draft = "slow-bread/1") more = ("draft", string draft) :: more
let swap old new_ = "page", `List [ `Assoc [ "old", string old; "new", string new_ ] ]

let does ?keeper run tool arguments =
  let told = call ?keeper run tool arguments in
  if told.refused then Alcotest.fail told.text;
  told

(* Two drafts with other colours. *)
let two_drafts ~sw folder =
  let run = start ~sw folder in
  ignore (does run "design_draw" first : told);
  ignore (does run "design_edit" (edit [ swap "느린" "바쁜"; "foundation", string "paper = #eee" ]) : told);
  run

let show more = ("design", string "slow-bread") :: more

let ask ?(decides = "look") drafts =
  show [ "drafts", `List (List.map (fun n -> `Int n) drafts); "question", string "어느 쪽이 가게 앞 같으세요?";
         "decides", string decides ]

let with_folder run () = in_a_folder (fun folder ->
    Eio_mock.Backend.run (fun () -> Eio.Switch.run (fun sw -> run ~sw folder)))
