(** See [lsp_questions.mli]. *)

type question =
  | References
  | Definition
  | Hover

let question_of_string = function
  | "references" -> Some References
  | "definition" -> Some Definition
  | "hover" -> Some Hover
  | _ -> None
;;

let string_of_question = function
  | References -> "references"
  | Definition -> "definition"
  | Hover -> "hover"
;;

(* A language server with no index answers [References] with the occurrences
   it can see, which is the ones in the file it was given -- one where the
   truth was three, measured (#30504). A short list reads like an answer, so
   the caller is refused before the question is asked.

   Here rather than in each surface: the Keeper tool and the REST question
   route already share the position arithmetic in [Lsp_position] so they
   cannot disagree about where a name sits. They should not be able to
   disagree about whether an answer is worth asking for either. *)
let reference_index_answer ~question presence =
  match question with
  | Definition | Hover -> Ok ()
  | References ->
    (match presence with
     | Lsp_reference_index.Present -> Ok ()
     | Lsp_reference_index.Missing { build_command; searched } ->
       (* The command first. This sentence reaches an operator on a line
          that truncates from the right -- measured at 200 columns, where it
          arrived as "Run: dun…" -- so the half they can act on has to
          survive the cut, and the explanation is what should be lost. *)
       Error
         (Printf.sprintf
            "references needs a reference index: run %s. None found under %s \
             -- until then the answer would name only this file's own \
             occurrences, which is not the same as there being only one."
            build_command
            searched))
;;


let method_of_question = function
  | References -> "textDocument/references"
  | Definition -> "textDocument/definition"
  | Hover -> "textDocument/hover"
;;

type location =
  { path : string
  ; line : int
  ; character : int
  }

module Symbol_kind = struct
  type t =
    | File
    | Module
    | Namespace
    | Package
    | Class
    | Method
    | Property
    | Field
    | Constructor
    | Enum
    | Interface
    | Function
    | Variable
    | Constant
    | String
    | Number
    | Boolean
    | Array
    | Object
    | Key
    | Null
    | Enum_member
    | Struct
    | Event
    | Operator
    | Type_parameter
    | Other of int

  (* The LSP [SymbolKind] numbers, 1 to 26. *)
  let of_code = function
    | 1 -> File
    | 2 -> Module
    | 3 -> Namespace
    | 4 -> Package
    | 5 -> Class
    | 6 -> Method
    | 7 -> Property
    | 8 -> Field
    | 9 -> Constructor
    | 10 -> Enum
    | 11 -> Interface
    | 12 -> Function
    | 13 -> Variable
    | 14 -> Constant
    | 15 -> String
    | 16 -> Number
    | 17 -> Boolean
    | 18 -> Array
    | 19 -> Object
    | 20 -> Key
    | 21 -> Null
    | 22 -> Enum_member
    | 23 -> Struct
    | 24 -> Event
    | 25 -> Operator
    | 26 -> Type_parameter
    | code -> Other code
  ;;

  let code = function
    | File -> 1
    | Module -> 2
    | Namespace -> 3
    | Package -> 4
    | Class -> 5
    | Method -> 6
    | Property -> 7
    | Field -> 8
    | Constructor -> 9
    | Enum -> 10
    | Interface -> 11
    | Function -> 12
    | Variable -> 13
    | Constant -> 14
    | String -> 15
    | Number -> 16
    | Boolean -> 17
    | Array -> 18
    | Object -> 19
    | Key -> 20
    | Null -> 21
    | Enum_member -> 22
    | Struct -> 23
    | Event -> 24
    | Operator -> 25
    | Type_parameter -> 26
    | Other code -> code
  ;;

  let to_string = function
    | File -> "file"
    | Module -> "module"
    | Namespace -> "namespace"
    | Package -> "package"
    | Class -> "class"
    | Method -> "method"
    | Property -> "property"
    | Field -> "field"
    | Constructor -> "constructor"
    | Enum -> "enum"
    | Interface -> "interface"
    | Function -> "function"
    | Variable -> "variable"
    | Constant -> "constant"
    | String -> "string"
    | Number -> "number"
    | Boolean -> "boolean"
    | Array -> "array"
    | Object -> "object"
    | Key -> "key"
    | Null -> "null"
    | Enum_member -> "enum_member"
    | Struct -> "struct"
    | Event -> "event"
    | Operator -> "operator"
    | Type_parameter -> "type_parameter"
    | Other _ -> "other"
  ;;
end

type symbol =
  { name : string
  ; kind : Symbol_kind.t
  ; detail : string option
  ; line : int
  ; character : int
  ; end_line : int
  ; children : symbol list
  }

type answer =
  | Locations of location list
  | Hover_text of string option
  | Symbols of symbol list

type error =
  | Server of Lsp_workspace_pool.error
  | Unparsed_answer of
      { method_ : string
      ; reason : string
      }

let pp_error fmt = function
  | Server err -> Lsp_workspace_pool.pp_error fmt err
  | Unparsed_answer { method_; reason } ->
    Fmt.pf fmt "unreadable answer to %s: %s" method_ reason
;;

let field obj name = List.assoc_opt name obj

let int_field obj name =
  match field obj name with
  | Some (`Int n) -> Some n
  | Some _ | None -> None
;;

(* A [Range]'s start. The end is where the symbol stops on that line, which
   tells a caller nothing it did not already ask for. *)
let start_of_range = function
  | `Assoc range ->
    (match field range "start" with
     | Some (`Assoc start) ->
       (match int_field start "line", int_field start "character" with
        | Some line, Some character -> Some (line, character)
        | (Some _ | None), (Some _ | None) -> None)
     | Some _ | None -> None)
  | _ -> None
;;

(* [Location] and [LocationLink] are both answers to [textDocument/definition];
   which one arrives is the server's choice, so both are read here. *)
let uri_and_range obj =
  match field obj "uri", field obj "range" with
  | Some (`String uri), Some range -> Some (uri, range)
  | (Some _ | None), (Some _ | None) ->
    let target_range =
      match field obj "targetSelectionRange" with
      | Some range -> Some range
      | None -> field obj "targetRange"
    in
    (match field obj "targetUri", target_range with
     | Some (`String uri), Some range -> Some (uri, range)
     | (Some _ | None), (Some _ | None) -> None)
;;

let location_of_json = function
  | `Assoc obj ->
    (match uri_and_range obj with
     | Some (uri, range) ->
       (match start_of_range range with
        | Some (line, character) ->
          Ok { path = Lsp_uri.path_of_file_uri uri; line; character }
        | None -> Error "range without a start position")
     | None -> Error "neither uri+range nor targetUri+targetRange")
  | _ -> Error "not an object"
;;

let locations_of_json json =
  let collect items =
    List.fold_left
      (fun acc item ->
        match acc, location_of_json item with
        | Error _, _ -> acc
        | Ok locations, Ok location -> Ok (location :: locations)
        | Ok _, Error reason -> Error reason)
      (Ok [])
      items
    |> Result.map List.rev
  in
  match json with
  | `Null -> Ok []
  | `List items -> collect items
  | `Assoc _ -> Result.map (fun location -> [ location ]) (location_of_json json)
  | _ -> Error "not a location, a list of locations, or null"
;;

(* [contents] is [MarkupContent], [MarkedString], or a list of the latter. Every
   shape carries its text in [value] except the bare string. *)
let rec markup_text = function
  | `String text -> Ok text
  | `Assoc obj ->
    (match field obj "value" with
     | Some (`String text) -> Ok text
     | Some _ | None -> Error "hover contents without a string value")
  | `List items ->
    List.fold_left
      (fun acc item ->
        match acc, markup_text item with
        | Error _, _ -> acc
        | Ok texts, Ok text -> Ok (text :: texts)
        | Ok _, Error reason -> Error reason)
      (Ok [])
      items
    |> Result.map (fun texts -> String.concat "\n\n" (List.rev texts))
  | _ -> Error "hover contents is not markup"
;;

let hover_of_json = function
  | `Null -> Ok None
  | `Assoc obj ->
    (match field obj "contents" with
     | Some (`Null) | None -> Ok None
     | Some contents -> Result.map Option.some (markup_text contents))
  | _ -> Error "not a hover or null"
;;

let answer_of_json question json =
  match question with
  | References | Definition ->
    Result.map (fun locations -> Locations locations) (locations_of_json json)
  | Hover -> Result.map (fun text -> Hover_text text) (hover_of_json json)
;;

let end_line_of_range = function
  | `Assoc range ->
    (match field range "end" with
     | Some (`Assoc end_) -> int_field end_ "line"
     | Some _ | None -> None)
  | _ -> None
;;

let all_ok items parse =
  List.fold_left
    (fun acc item ->
      match acc, parse item with
      | Error _, _ -> acc
      | Ok parsed, Ok one -> Ok (one :: parsed)
      | Ok _, Error reason -> Error reason)
    (Ok [])
    items
  |> Result.map List.rev
;;

(* [textDocument/documentSymbol] answers [DocumentSymbol] (a tree: the name's
   [selectionRange] inside the whole [range], with [children]) or
   [SymbolInformation] (flat: a [location] and a [containerName]). Which one
   arrives is the server's choice even when the client says it reads the
   tree, so both are read. A flat answer stays flat: rebuilding a tree from
   container names would guess at what the server did not say. *)
let rec symbol_of_json = function
  | `Assoc obj ->
    let name =
      match field obj "name" with
      | Some (`String name) -> Ok name
      | Some _ | None -> Error "a symbol without a string name"
    in
    let kind =
      match int_field obj "kind" with
      | Some code -> Ok (Symbol_kind.of_code code)
      | None -> Error "a symbol without a numeric kind"
    in
    let detail =
      match field obj "detail" with
      | Some (`String detail) when detail <> "" -> Some detail
      | Some _ | None -> None
    in
    let place =
      match field obj "selectionRange", field obj "range", field obj "location" with
      | Some selection, Some range, _ ->
        (match start_of_range selection, end_line_of_range range with
         | Some (line, character), Some end_line -> Ok (line, character, end_line)
         | (Some _ | None), (Some _ | None) -> Error "a document symbol without a start and an end")
      | (Some _ | None), (Some _ | None), Some (`Assoc location) ->
        (match field location "range" with
         | Some range ->
           (match start_of_range range, end_line_of_range range with
            | Some (line, character), Some end_line -> Ok (line, character, end_line)
            | (Some _ | None), (Some _ | None) -> Error "a symbol location without a start and an end")
         | None -> Error "a symbol location without a range")
      | (Some _ | None), (Some _ | None), (Some _ | None) ->
        Error "neither selectionRange+range nor location"
    in
    let children =
      match field obj "children" with
      | Some (`List items) -> all_ok items symbol_of_json
      | Some `Null | None -> Ok []
      | Some _ -> Error "symbol children is not a list"
    in
    (match name, kind, place, children with
     | Ok name, Ok kind, Ok (line, character, end_line), Ok children ->
       Ok { name; kind; detail; line; character; end_line; children }
     | (Error reason, _, _, _)
     | (Ok _, Error reason, _, _)
     | (Ok _, Ok _, Error reason, _)
     | (Ok _, Ok _, Ok _, Error reason) -> Error reason)
  | _ -> Error "a symbol is not an object"
;;

let symbols_of_json = function
  | `Null -> Ok []
  | `List items -> all_ok items symbol_of_json
  | _ -> Error "not a list of symbols or null"
;;

type document =
  { path : string
  ; text : string
  }

let host_document ~path =
  try Ok { path; text = In_channel.with_open_bin path In_channel.input_all } with
  | Sys_error reason -> Error (Printf.sprintf "cannot read %s: %s" path reason)
;;

let text_document_id uri = `Assoc [ "uri", `String uri ]

type request =
  | At of
      { question : question
      ; line : int
      ; character : int
      }
  | Outline

let position_params ~uri ~line ~character ~question =
  let base =
    [ "textDocument", text_document_id uri
    ; "position", `Assoc [ "line", `Int line; "character", `Int character ]
    ]
  in
  match question with
  | References ->
    (* Without the declaration a caller that asked "where is this used" has to
       ask "where does it come from" as a second question to see the whole
       set. *)
    `Assoc (base @ [ "context", `Assoc [ "includeDeclaration", `Bool true ] ])
  | Definition | Hover -> `Assoc base
;;

let ask pool ~language ~workspace_root ~document ~request =
  let uri = Lsp_uri.file_uri_of_path document.path in
  let method_, params, read =
    match request with
    | At { question; line; character } ->
      ( method_of_question question
      , position_params ~uri ~line ~character ~question
      , answer_of_json question )
    | Outline ->
      ( "textDocument/documentSymbol"
      , `Assoc [ "textDocument", text_document_id uri ]
      , fun json -> Result.map (fun symbols -> Symbols symbols) (symbols_of_json json) )
  in
  let readiness=match request,language with
    | At { question = References; _ },Lsp_process_manager.Python -> Lsp_workspace_pool.Versioned_diagnostics
    | (At { question = Definition | Hover; _ } | Outline),_
    | At { question = References; _ },(Ocaml | Typescript | Javascript | Rust | Go | C | Cpp | Swift
        | Java | Kotlin | Ruby | Php | Lua | Bash | Json | Yaml | Zig | Haskell
        | Elixir | Dart | Scala | Csharp | Markdown) -> Lsp_workspace_pool.Open_notification in
  match Lsp_workspace_pool.ask_document pool ~language ~workspace_root ~uri ~text:document.text
      ~readiness ~method_ ~params with
  | Error err -> Error (Server err)
  | Ok json ->
    match read json with
    | Ok answer -> Ok answer
    | Error reason -> Error (Unparsed_answer {method_;reason})
;;
