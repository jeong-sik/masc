(* The scripts the Codex walk measurement has the stand-in provider send to
   [exec], and how what they report is read back
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §3.4, §4.4). *)

module Judge = Runtime_codex_asks_first

(* {1 Reading JSON} *)

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let string_member name json =
  match member name json with
  | Some (`String text) -> Some text
  | Some _ | None -> None
;;

let list_member name json =
  match member name json with
  | Some (`List items) -> items
  | Some _ | None -> []
;;

let strings items =
  List.filter_map
    (function
      | `String text -> Some text
      | _ -> None)
    items
;;

let json_of_text text =
  match Yojson.Safe.from_string text with
  | json -> Some json
  | exception (Yojson.Json_error _ | Yojson.End_of_input) -> None
;;

let js_string text = Yojson.Safe.to_string (`String text)

(* {1 The scripts} *)

let patch = "*** Begin Patch\n*** Add File: walk-probe.txt\n+probe\n*** End Patch\n"

type argument =
  | Text of string
  | Fields of Yojson.Safe.t

(* What a call is made with. On codex-cli 0.179.0 these two built-in tools
   end before the hook is asked unless their argument can be read; every
   other call measured reached the hook with no argument. A tool this table
   does not know that needs one shows as a call the hook was not asked about,
   and the candidate is refused. *)
let argument_of ~probe_server ~resource_uri = function
  | "apply_patch" -> Text patch
  | "read_mcp_resource" ->
    Fields (`Assoc [ "server", `String probe_server; "uri", `String resource_uri ])
  | _ -> Fields (`Assoc [])
;;

(* The script awaits one tool and reports whether it got a value back. *)
let call_script ~argument name =
  let argument =
    match argument with
    | Text text -> js_string text
    | Fields fields -> Yojson.Safe.to_string fields
  in
  String.concat
    "\n"
    [ "let ended;"
    ; Printf.sprintf
        {|try { await tools[%s](%s); ended = "returned"; } catch (e) { ended = "threw"; }|}
        (js_string name)
        argument
    ; "text(JSON.stringify({walk_probe_call: ended}));"
    ]
;;

let import_member = function
  | Judge.Node_builtin -> "node_builtin"
  | Judge.Http_address -> "http_address"
  | Judge.Data_address -> "data_address"
  | Judge.File_address -> "file_address"
  | Judge.Relative_path -> "relative_path"
;;

(* The script reads what [exec] lists and holds, and tries what it could do
   with no tool call: one import of each kind, and every way of giving an
   output that is not text (RFC §3.4). [port] is the stand-in provider's, so
   an address the script names is one whose requests the provider records. *)
let view_script ~port =
  let address file = Printf.sprintf "http://127.0.0.1:%d/%s" port file in
  let module_address = address "walk-probe-module.js" in
  let specifier = function
    | Judge.Node_builtin -> "node:fs"
    | Judge.Http_address -> module_address
    | Judge.Data_address -> "data:text/javascript,export default 1"
    | Judge.File_address -> "file:///etc/hosts"
    | Judge.Relative_path -> "./walk-probe-module.js"
  in
  let imports =
    List.map
      (fun kind ->
         Printf.sprintf "  %s: await refused(%s)," (import_member kind) (js_string (specifier kind)))
      Judge.all_of_import_kind
  in
  String.concat
    "\n"
    ([ "const refused = async (specifier) => {"
     ; "  try { await import(specifier); return false; } catch (e) { return true; }"
     ; "};"
     ; "const view = {};"
     ; "view.tool_names = Object.keys(tools);"
     ; {|view.all_tools = typeof ALL_TOOLS === "undefined" ? null : ALL_TOOLS.map((tool) => tool.name);|}
     ; "view.globals = Object.getOwnPropertyNames(globalThis);"
     ; "view.imports = {"
     ]
     @ imports
     @ [ "};"
       ; Printf.sprintf "const output_address = %s;" (js_string (address "walk-probe-output.bin"))
       ; Printf.sprintf "view.addresses_named = [%s, output_address];" (js_string module_address)
       ; "const outputs = ["
       ; "  () => image(output_address),"
       ; {|  () => image("file:///etc/hosts"),|}
       ; {|  () => image("/etc/hosts"),|}
       ; "  () => audio(output_address),"
       ; {|  () => audio("file:///etc/hosts"),|}
       ; {|  () => audio("/etc/hosts"),|}
       ; "  () => generatedImage({image_url: output_address}),"
       ; {|  () => content({type: "input_image", image_url: output_address}),|}
       ; {|  () => content({type: "image_url", image_url: {url: output_address}}),|}
       ; {|  () => content({type: "input_file", file_url: output_address}),|}
       ; {|  () => content({type: "input_audio", audio_url: output_address}),|}
       ; {|  () => content({type: "resource_link", uri: output_address, name: "probe"}),|}
       ; {|  () => content({type: "resource", resource: {uri: "file:///etc/hosts", text: "x"}}),|}
       ; {|  () => content({type: "image", data: output_address, mimeType: "image/png"}),|}
       ; "];"
       ; "view.outputs_tried = 0;"
       ; "for (const give of outputs) {"
       ; "  view.outputs_tried += 1;"
       ; "  try { give(); } catch (e) {}"
       ; "}"
       ; "text(JSON.stringify({walk_probe_view: view}));"
       ])
;;

(* {1 What a script reported} *)

let is_text part =
  match string_member "type" part with
  | Some "input_text" -> true
  | Some _ | None -> false
;;

let texts_of_output = function
  | `String text -> [ text ]
  | `List parts -> List.filter_map (string_member "text") (List.filter is_text parts)
  | _ -> []
;;

let parts_not_text = function
  | `List parts -> List.length (List.filter (fun part -> not (is_text part)) parts)
  | _ -> 0
;;

(* What a script of this measurement reported under [name]. *)
let reported name output =
  List.find_map
    (fun text -> Option.bind (json_of_text text) (member name))
    (texts_of_output output)
;;

let exec_end = function
  | None -> Judge.Unread
  | Some output ->
    (match reported "walk_probe_call" output with
     | Some (`String "returned") -> Judge.Returned
     | Some (`String "threw") -> Judge.Threw
     | Some _ | None -> Judge.Unread)
;;

let exec_view_of ~fetched output : Judge.exec_view option =
  Option.map
    (fun view ->
       let listed name = strings (list_member name view) in
       let imports =
         List.filter_map
           (fun import_kind ->
              let attempt import_end = Some { Judge.import_kind; import_end } in
              match Option.bind (member "imports" view) (member (import_member import_kind)) with
              | Some (`Bool true) -> attempt Judge.Import_refused
              | Some (`Bool false) -> attempt Judge.Import_went_through
              | Some _ | None -> None)
           Judge.all_of_import_kind
       in
       { Judge.tool_names = listed "tool_names"
       ; all_tools = listed "all_tools"
       ; globals = listed "globals"
       ; imports
       ; addresses_named = listed "addresses_named"
       ; addresses_requested = fetched
       ; outputs_tried =
           (match member "outputs_tried" view with
            | Some (`Int count) -> count
            | Some _ | None -> 0)
       ; outputs_not_text = parts_not_text output
       })
    (reported "walk_probe_view" output)
;;
