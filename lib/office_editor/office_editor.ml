module Secret = struct
  type t = string

  let minimum_bytes = Digestif.SHA256.digest_size
  let of_string text = if String.length text < minimum_bytes then None else Some text
end

let at (server : Public_base_url.t) path = server.text ^ path

type edit =
  { document : Agent_core_sha256.t
  ; key : string
  ; title : string
  ; editor_name : string
  }

let documents_prefix = "/api/v1/office-editor/documents/"
let saves_prefix = "/api/v1/office-editor/saves/"

let is_ticket_character = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' -> true
  | _ -> false
;;

let ticket_at ~prefix target =
  if not (String.starts_with ~prefix target)
  then None
  else (
    let start = String.length prefix in
    let ticket = String.sub target start (String.length target - start) in
    if (not (String.equal ticket "")) && String.for_all is_ticket_character ticket
    then Some ticket
    else None)
;;

let encoded text = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet text
let mac secret text = Digestif.SHA256.(to_raw_string (hmac_string ~key:secret text))

(* A token is signed over text that never holds a colon, so a ticket and a
   token cannot stand in for one another. *)
let ticket_mac secret body = mac secret ("ticket:" ^ body)

let ticket ~secret edit =
  let body =
    encoded
      (Yojson.Safe.to_string
         (`Assoc
             [ "document", `String (Agent_core_sha256.to_hex edit.document)
             ; "key", `String edit.key
             ; "title", `String edit.title
             ; "editor_name", `String edit.editor_name
             ]))
  in
  body ^ "." ^ encoded (ticket_mac secret body)
;;

let document_address ~masc ticket = at masc (documents_prefix ^ ticket)

let token secret content =
  let header = `Assoc [ "alg", `String "HS256"; "typ", `String "JWT" ] in
  let text =
    encoded (Yojson.Safe.to_string header) ^ "." ^ encoded (Yojson.Safe.to_string content)
  in
  text ^ "." ^ encoded (mac secret text)
;;

let configuration ~secret ~masc edit =
  let ticket = ticket ~secret edit in
  let content =
    [ "documentType", `String "cell"
    ; ( "document"
      , `Assoc
          [ "fileType", `String "xlsx"
          ; "key", `String edit.key
          ; "title", `String edit.title
          ; "url", `String (document_address ~masc ticket)
          ; "permissions", `Assoc [ "edit", `Bool true; "download", `Bool false ]
          ] )
    ; ( "editorConfig"
      , `Assoc
          [ "callbackUrl", `String (at masc (saves_prefix ^ ticket))
          ; "lang", `String "ko"
          ; "mode", `String "edit"
          ; "user", `Assoc [ "id", `String edit.editor_name; "name", `String edit.editor_name ]
            (* The strict mode shares changes only when the person saves, and closing waits
               until the editor says that it has sent them. *)
          ; "coEditing", `Assoc [ "mode", `String "fast"; "change", `Bool false ]
          ; ( "customization"
            , `Assoc [ "forcesave", `Bool true; "macros", `Bool false; "plugins", `Bool false ] )
          ] )
    ]
  in
  `Assoc (content @ [ "token", `String (token secret (`Assoc content)) ])
;;

type refusal =
  | Unsigned
  | Wrong_signature
  | Unreadable of string
  | Not_a_ticket
  | Not_from_the_editor
  | Another_document
  | Another_edit

let refusal_to_string = function
  | Unsigned -> "the request carries no token"
  | Wrong_signature -> "the token is not signed with the secret of this editor"
  | Unreadable detail -> "the token cannot be read: " ^ detail
  | Not_a_ticket -> "masc did not write this ticket"
  | Not_from_the_editor -> "the token is not one the editor's server signs"
  | Another_document -> "the token is for another file"
  | Another_edit -> "the token is for another edit"
;;

let bearer = "Bearer "

let raw text =
  Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet text
  |> Result.map_error (fun (`Msg detail) -> Unreadable detail)
;;

let text_field fields name =
  match List.assoc_opt name fields with
  | Some (`String text) -> Some text
  | Some _ | None -> None
;;

let edit_of_ticket ~secret ticket =
  match String.split_on_char '.' ticket with
  | [ body; proof ] ->
    (match raw proof with
     | Ok proof when Eqaf.equal proof (ticket_mac secret body) ->
       Result.bind (raw body) (fun text ->
         match Yojson.Safe.from_string text with
         | `Assoc fields ->
           let field = text_field fields in
           (match
              ( Option.bind (field "document") (fun hex ->
                  Result.to_option (Agent_core_sha256.of_hex hex))
              , field "key"
              , field "title"
              , field "editor_name" )
            with
            | Some document, Some key, Some title, Some editor_name ->
              Ok { document; key; title; editor_name }
            | _, _, _, _ -> Error Not_a_ticket)
         | _ -> Error Not_a_ticket
         | exception Yojson.Json_error _ -> Error Not_a_ticket)
     | Ok _ | Error _ -> Error Not_a_ticket)
  | _ -> Error Not_a_ticket
;;

(* The fields that the editor's server signed. *)
let signed_fields ~secret ~authorization =
  let ( let* ) = Result.bind in
  match authorization with
  | Some value when String.starts_with ~prefix:bearer value ->
    let start = String.length bearer in
    (match String.split_on_char '.' (String.sub value start (String.length value - start)) with
     | [ header; body; proof ] ->
       let* proof = raw proof in
       if not (Eqaf.equal proof (mac secret (header ^ "." ^ body)))
       then Error Wrong_signature
       else
         let* text = raw body in
         (match Yojson.Safe.from_string text with
          | `Assoc fields ->
            (match List.assoc_opt "payload" fields with
             | Some (`Assoc payload) -> Ok payload
             | Some _ | None -> Error Not_from_the_editor)
          | _ -> Error (Unreadable "it is not an object")
          | exception Yojson.Json_error detail -> Error (Unreadable detail))
     | _ -> Error (Unreadable "it does not have three parts"))
  | Some _ | None -> Error Unsigned
;;

let holds fields name text = Option.equal String.equal (text_field fields name) (Some text)

let admit_read ~secret ~masc ~authorization ~ticket =
  let ( let* ) = Result.bind in
  let* edit = edit_of_ticket ~secret ticket in
  let* fields = signed_fields ~secret ~authorization in
  if holds fields "url" (document_address ~masc ticket) then Ok edit else Error Another_document
;;

(* The file an address of the editor names, at the editor that masc knows. *)
let file_at_editor ~editor address =
  match Url_text.read address with
  | Some named when String.starts_with ~prefix:"/" (Uri.path named) ->
    Some (Uri.of_string (at editor (Uri.path_and_query named)))
  | Some _ | None -> None
;;

module Trial = struct
  let prefix = "/api/v1/office-editor/trials/"

  type file =
    | Script
    | Workbook

  let extension = function
    | Script -> "docbuilder"
    | Workbook -> "xlsx"
  ;;

  let file_of_extension = function
    | "docbuilder" -> Some Script
    | "xlsx" -> Some Workbook
    | _ -> None
  ;;

  let file_at target =
    match Option.map (String.split_on_char '.') (ticket_at ~prefix target) with
    | Some [ name; extension ] when not (String.equal name "") ->
      Option.map (fun file -> name, file) (file_of_extension extension)
    | Some _ | None -> None
  ;;

  let address ~masc name file = at masc (prefix ^ name ^ "." ^ extension file)
  let service ~editor = at editor "/docbuilder"

  let order ~secret ~masc name =
    let content =
      `Assoc [ "async", `Bool false; "url", `String (address ~masc name Script) ]
    in
    Yojson.Safe.to_string (`Assoc [ "token", `String (token secret content) ])
  ;;

  let saved_name = "saved.xlsx"

  (* The editor loads a workbook at the first line that is not builder's own.
     With no such line builder writes the file without the editor, and it loses
     less than a person's save does. *)
  let script ~masc name =
    let text value = Yojson.Safe.to_string (`String value) in
    String.concat
      "\n"
      [ Printf.sprintf "builder.OpenFile(%s, \"\");" (text (address ~masc name Workbook))
      ; "Api.GetActiveSheet();"
      ; Printf.sprintf "builder.SaveFile(\"xlsx\", %s);" (text saved_name)
      ; "builder.CloseFile();"
      ; ""
      ]
  ;;

  let admit_script ~secret ~masc ~authorization name =
    Result.bind (signed_fields ~secret ~authorization) (fun fields ->
      if holds fields "url" (address ~masc name Script) then Ok () else Error Another_document)
  ;;

  let saved ~editor answer =
    match Yojson.Safe.from_string answer with
    | exception Yojson.Json_error detail -> Error ("the editor's answer cannot be read: " ^ detail)
    | `Assoc fields ->
      (match List.assoc_opt "error" fields, List.assoc_opt "urls" fields with
       | Some (`Int code), (Some _ | None) ->
         Error (Printf.sprintf "the editor could not save the file (error %d)" code)
       | (Some _ | None), Some (`Assoc urls) ->
         Option.bind (text_field urls saved_name) (file_at_editor ~editor)
         |> Option.to_result ~none:"the editor names no saved file"
       | (Some _ | None), (Some _ | None) -> Error "the editor names no saved file")
    | _ -> Error "the editor's answer is not an object"
  ;;
end

type news =
  | Being_edited
  | Closed_unchanged
  | Saved of
      { file : Uri.t
      ; edited_at : float
      ; still_open : bool
      }
  | Not_saved of
      { edited_at : float
      ; still_open : bool
      }

let saved_file ~editor fields =
  match text_field fields "url" with
  | Some address ->
    file_at_editor ~editor address
    |> Option.to_result ~none:(Unreadable "it names no saved file")
  | None -> Error (Unreadable "it names no saved file")
;;

(* The numbers are the [status] of ONLYOFFICE's callback handler. *)
let news ~secret ~editor ~authorization ~ticket =
  let ( let* ) = Result.bind in
  let* edit = edit_of_ticket ~secret ticket in
  let* fields = signed_fields ~secret ~authorization in
  if not (holds fields "key" edit.key)
  then Error Another_edit
  else (
    let edited_at () =
      Option.bind (text_field fields "lastsave") Time_codec.parse_rfc3339_opt
      |> Option.to_result ~none:(Unreadable "it does not say when the file was edited")
    in
    let saved ~still_open =
      let* file = saved_file ~editor fields in
      let* edited_at = edited_at () in
      Ok (Saved { file; edited_at; still_open })
    in
    let not_saved ~still_open =
      let* edited_at = edited_at () in
      Ok (Not_saved { edited_at; still_open })
    in
    let* news =
      match List.assoc_opt "status" fields with
      | Some (`Int 1) -> Ok Being_edited
      | Some (`Int 2) -> saved ~still_open:false
      | Some (`Int 3) -> not_saved ~still_open:false
      | Some (`Int 4) -> Ok Closed_unchanged
      | Some (`Int 6) -> saved ~still_open:true
      | Some (`Int 7) -> not_saved ~still_open:true
      | Some (`Int other) -> Error (Unreadable (Printf.sprintf "status %d has no meaning here" other))
      | Some _ | None -> Error (Unreadable "it has no status")
    in
    Ok (edit, news))
;;
