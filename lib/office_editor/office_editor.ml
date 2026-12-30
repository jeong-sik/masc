module Secret = struct
  type t = string

  let minimum_bytes = Digestif.SHA256.digest_size
  let of_string text = if String.length text < minimum_bytes then None else Some text
end

module Origin = struct
  type t =
    { scheme : string
    ; host : string
    ; port : int option
    }

  let of_string text =
    match Url_text.read_as_written text with
    | None -> Error ("not a server: it needs " ^ Url_text.readable_server)
    | Some uri ->
      (match Uri.scheme uri, Uri.host uri, Uri.path uri with
       | Some (("http" | "https") as scheme), Some host, ("" | "/")
         when Option.is_none (Uri.userinfo uri)
              && Option.is_none (Uri.verbatim_query uri)
              && Option.is_none (Uri.fragment uri) ->
         Ok { scheme; host; port = Uri.port uri }
       | _, _, _ -> Error "write only http or https, a host and a port")
  ;;

  let uri { scheme; host; port } = Uri.make ~scheme ~host ?port ()
  let to_string t = Uri.to_string (uri t)
  let at t path = Uri.to_string (Uri.with_path (uri t) path)

  (* The path and query of [named], at this server. *)
  let instead t named =
    Uri.with_uri
      ~scheme:(Some t.scheme)
      ~userinfo:None
      ~host:(Some t.host)
      ~port:t.port
      ~fragment:None
      named
  ;;
end

type edit =
  { ticket : string
  ; key : string
  ; title : string
  ; editor_name : string
  }

let documents_prefix = "/api/v1/office-editor/documents/"
let saves_prefix = "/api/v1/office-editor/saves/"
let document_address ~masc edit = Origin.at masc (documents_prefix ^ edit.ticket)

let encoded text = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet text
let mac secret text = Digestif.SHA256.(to_raw_string (hmac_string ~key:secret text))

let token secret content =
  let header = `Assoc [ "alg", `String "HS256"; "typ", `String "JWT" ] in
  let text =
    encoded (Yojson.Safe.to_string header) ^ "." ^ encoded (Yojson.Safe.to_string content)
  in
  text ^ "." ^ encoded (mac secret text)
;;

let configuration ~secret ~masc edit =
  let content =
    [ "documentType", `String "cell"
    ; ( "document"
      , `Assoc
          [ "fileType", `String "xlsx"
          ; "key", `String edit.key
          ; "title", `String edit.title
          ; "url", `String (document_address ~masc edit)
          ; "permissions", `Assoc [ "edit", `Bool true; "download", `Bool false ]
          ] )
    ; ( "editorConfig"
      , `Assoc
          [ "callbackUrl", `String (Origin.at masc (saves_prefix ^ edit.ticket))
          ; "lang", `String "ko"
          ; "mode", `String "edit"
          ; "user", `Assoc [ "id", `String edit.editor_name; "name", `String edit.editor_name ]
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
  | Not_from_the_editor
  | Another_document
  | Another_edit

let refusal_to_string = function
  | Unsigned -> "the request carries no token"
  | Wrong_signature -> "the token is not signed with the secret of this editor"
  | Unreadable detail -> "the token cannot be read: " ^ detail
  | Not_from_the_editor -> "the token is not one the editor's server signs"
  | Another_document -> "the token is for another file"
  | Another_edit -> "the token is for another edit"
;;

let bearer = "Bearer "

let raw text =
  Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet text
  |> Result.map_error (fun (`Msg detail) -> Unreadable detail)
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

let holds fields name text =
  match List.assoc_opt name fields with
  | Some (`String value) -> String.equal value text
  | Some _ | None -> false
;;

let admit_read ~secret ~masc ~authorization edit =
  match signed_fields ~secret ~authorization with
  | Error _ as refused -> refused
  | Ok fields ->
    if holds fields "url" (document_address ~masc edit) then Ok () else Error Another_document
;;

type news =
  | Being_edited
  | Closed_unchanged
  | Saved of
      { file : Uri.t
      ; still_open : bool
      }
  | Not_saved of { still_open : bool }

let saved_file ~editor fields =
  match List.assoc_opt "url" fields with
  | Some (`String address) ->
    (match Url_text.read address with
     | Some named when String.starts_with ~prefix:"/" (Uri.path named) ->
       Ok (Origin.instead editor named)
     | Some _ | None -> Error (Unreadable "it names no saved file"))
  | Some _ | None -> Error (Unreadable "it names no saved file")
;;

(* The numbers are the [status] of ONLYOFFICE's callback handler. *)
let news ~secret ~editor ~authorization edit =
  let ( let* ) = Result.bind in
  let* fields = signed_fields ~secret ~authorization in
  if not (holds fields "key" edit.key)
  then Error Another_edit
  else (
    let saved ~still_open =
      Result.map (fun file -> Saved { file; still_open }) (saved_file ~editor fields)
    in
    match List.assoc_opt "status" fields with
    | Some (`Int 1) -> Ok Being_edited
    | Some (`Int 2) -> saved ~still_open:false
    | Some (`Int 3) -> Ok (Not_saved { still_open = false })
    | Some (`Int 4) -> Ok Closed_unchanged
    | Some (`Int 6) -> saved ~still_open:true
    | Some (`Int 7) -> Ok (Not_saved { still_open = true })
    | Some (`Int other) -> Error (Unreadable (Printf.sprintf "status %d has no meaning here" other))
    | Some _ | None -> Error (Unreadable "it has no status"))
;;
