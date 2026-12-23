module Laws = Outside_text_laws
module Writer = Outside_text_writer

(* What stands under [key], when it holds anything. *)
let held key : Yojson.Safe.t -> Yojson.Safe.t list = function
  | `Assoc fields ->
    List.filter_map
      (fun (name, (value : Yojson.Safe.t)) ->
         match value with
         | `Null | `List [] -> None
         | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List (_ :: _) ->
           if String.equal name key then Some value else None)
      fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
;;

let holds key message =
  match held key message with
  | [] -> false
  | _ :: _ -> true
;;

(* Discord shows these with a message and does not say who wrote them: the
   reactions it only counts, a forwarded copy, the name of a thread. *)
let unnamed_parts = [ "reactions"; "message_snapshots"; "thread" ]

let rec message value : Writer.identity list =
  let author = Writer.discord_author ~bot_user_id:None value in
  let unnamed =
    match author with
    | Some ((Laws.This_bot | Laws.App), (_ : string)) -> unnamed_parts
    (* Under an account's message an embed is a preview of someone's page. *)
    | Some (Laws.Account, (_ : string)) | None -> "embeds" :: unnamed_parts
  in
  let others = List.concat_map message (held "referenced_message" value) in
  Laws.discord_writer author
  :: (if List.exists (fun key -> holds key value) unnamed
      then Laws.Unknown_writer :: others
      else others)
;;

let messages : Yojson.Safe.t -> Writer.identity list = function
  | `List page -> List.concat_map message page
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    [ Laws.Unknown_writer ]
;;

let member value : Writer.identity = Laws.discord_writer (Writer.discord_member value)

let members : Yojson.Safe.t -> Writer.identity list = function
  | `List rows -> List.map member rows
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    [ Laws.Unknown_writer ]
;;
