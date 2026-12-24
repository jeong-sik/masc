type t = { files : (string * (string * string)) list; layout : Yojson.Safe.t; name : string }

let ( let* ) = Result.bind
let most_frames = 100

let page = "/"

let paths = [
  page, "index.html", "text/html; charset=utf-8";
  "/screen.mjs", "screen.mjs", "text/javascript; charset=utf-8";
  "/play.mjs", "play.mjs", "text/javascript; charset=utf-8";
  "/screen.css", "screen.css", "text/css; charset=utf-8";
  "/themes.json", "themes.json", "application/json; charset=utf-8";
]

let file (path, name, mime) = match Trpg_table_worker_files.read ("screen/" ^ name) with
  | Some text -> Ok (path, (mime, text))
  | None -> Error ("the worker carries no screen/" ^ name)

(* Where index.html holds the name of the page, empty as the package has it. *)
let before_slot = {|data-page="|}
let after_slot = {|"|}
let slot = before_slot ^ after_slot

let parts_around needle text =
  let size = String.length needle in
  let rec from at start =
    if at + size > String.length text then [ String.sub text start (String.length text - start) ]
    else if String.equal (String.sub text at size) needle then
      String.sub text start (at - start) :: from (at + size) (at + size)
    else from (at + 1) start in
  from 0 0

let load () =
  let layout : Yojson.Safe.t = `Assoc (("limit", `Int most_frames) :: Trpg_table.Screen.layout ()) in
  let* files = Masc_result_list.map file paths in
  let texts = Yojson.Safe.to_string layout :: List.map (fun (_, (_, text)) -> text) files in
  let name = Digestif.SHA256.(to_hex (digestv_string texts)) in
  let named (path, (mime, text)) =
    if not (String.equal path page) then Ok (path, (mime, text))
    else
      match parts_around slot text with
      | [ before; after ] -> Ok (path, (mime, before ^ before_slot ^ name ^ after_slot ^ after))
      | [] | [ _ ] | _ :: _ :: _ :: _ -> Error "screen/index.html does not hold one slot for its name" in
  let* files = Masc_result_list.map named files in
  Ok { files; layout; name }
