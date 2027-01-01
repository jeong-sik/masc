type voice =
  { name : string
  ; language_code : string
  }

let is_letter = function
  | 'a' .. 'z' | 'A' .. 'Z' -> true
  | _ -> false
;;

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

(* ISO 639 languages have two or three letters. A region is two letters of ISO
   3166 or three digits of UN M.49. *)
let is_language part =
  (String.length part = 2 || String.length part = 3) && String.for_all is_letter part
;;

let is_region part =
  (String.length part = 2 && String.for_all is_letter part)
  || (String.length part = 3 && String.for_all is_digit part)
;;

let voice_of_string text =
  let name = String.trim text in
  match String.split_on_char '-' name with
  | language :: region :: (_ :: _ as own_name)
    when is_language language
         && is_region region
         && List.for_all (fun part -> part <> "") own_name ->
    Some { name; language_code = language ^ "-" ^ region }
  | _ -> None
;;

let expected_voice =
  "a full Google voice name that starts with its language, such as ko-KR-Chirp3-HD-Charon"
;;

let request_body voice ~message =
  `Assoc
    [ "input", `Assoc [ "text", `String message ]
    ; ( "voice"
      , `Assoc
          [ "languageCode", `String voice.language_code; "name", `String voice.name ] )
    ; "audioConfig", `Assoc [ "audioEncoding", `String "MP3" ]
    ]
;;

let clip_of_answer body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> Error "the answer is not JSON"
  | `Assoc fields ->
    (match List.assoc_opt "audioContent" fields with
     | Some (`String encoded) ->
       (match Base64.decode encoded with
        | Ok clip -> Ok clip
        | Error (`Msg _) -> Error "the answer's audioContent is not base64")
     | Some _ | None -> Error "the answer has no audioContent")
  | _ -> Error "the answer is not a JSON object"
;;
