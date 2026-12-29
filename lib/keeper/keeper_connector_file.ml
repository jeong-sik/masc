type kind = Attachment_store.media_kind = Image | Audio | Video | Document

type budget =
  { images : int
  ; documents : int
  ; sounds : int
  ; videos : int
  }

let full_budget () =
  { images = Keeper_vision_tool.max_image_bytes ()
  ; documents = Attachment_store.max_bytes ()
  ; sounds = Attachment_store.max_bytes ()
  ; videos = Attachment_store.max_video_bytes ()
  }
;;

let capped ~max_bytes =
  { images = max_bytes; documents = max_bytes; sounds = max_bytes; videos = max_bytes }

let left_for b = function
  | Image -> b.images
  | Document -> b.documents
  | Audio -> b.sounds
  | Video -> b.videos

let spend b kind bytes =
  let left = left_for b kind - bytes in
  match kind with
  | Image -> { b with images = left }
  | Document -> { b with documents = left }
  | Audio -> { b with sounds = left }
  | Video -> { b with videos = left }

let kind_of_format format =
  let open Attachment_store in
  match format with
  | Audio_midi -> None
  | Image_png | Image_jpeg | Image_webp | Image_gif
  | Document _ | Text _
  | Audio_mpeg | Audio_wav | Audio_ogg | Audio_mp4 | Audio_webm
  | Video_mp4 | Video_webm | Video_quicktime -> Some (media_kind_of_mime format)

let supported_kind value = Option.bind (Attachment_store.mime_of_string value) kind_of_format

let expected = function
  | None -> Some Document
  | Some value when Attachment_store.normalize_mime_header value = "application/octet-stream" ->
    Some Document
  | Some value -> supported_kind value

type source = Original of kind | Preview

let store ~store ~budget ~source ~retention ~created_by ?declared_mime ?filename bytes =
  let max_bytes = left_for budget (match source with Original kind -> kind | Preview -> Image) in
  let format_limit format =
    match source, kind_of_format format with
    | (Original _ | Preview), None | Preview, Some (Document | Audio | Video) -> None
    | Original _, Some kind -> Some (left_for budget kind)
    | Preview, Some Image -> Some (left_for budget Image)
  in
  Attachment_store.put ~max_bytes ~format_limit ?declared_mime ?filename
    ~origin:Attachment_store.Connector_inbound ~created_by ~retention store ~bytes
;;

module Ids = Map.Make (String)

let collect ~budget ~kind ~read ~duplicate inputs =
  (* Each queue already follows upload order. Read them in priority
     order under the shared deadline, then merge by their original
     positions. In particular a later, faster copy cannot take the name
     of an earlier upload that spent the same bytes. *)
  let rec group index first sounds videos = function
    | [] -> first, sounds, videos
    | item :: rest ->
      let job = index, item in
      match kind item with
      | Image | Document -> group (index + 1) (job :: first) sounds videos rest
      | Audio -> group (index + 1) first (job :: sounds) videos rest
      | Video -> group (index + 1) first sounds (job :: videos) rest
  in
  let run state jobs =
    List.fold_left_map (fun ((budget, spent) as state) (index, input) ->
      let source, result = read budget input in
      let state =
        match result with
        | Error _ -> state
        | Ok (file : Keeper_chat_store.attachment) ->
          if Ids.mem file.id spent then state
          else spend budget file.att_type file.size, Ids.add file.id () spent
      in
      state, (index, source, result))
      state (List.rev jobs)
  in
  let first, sounds, videos = group 0 [] [] [] inputs in
  let state, first = run (budget, Ids.empty) first in
  let state, sounds = run state sounds in
  let _, videos = run state videos in
  let merge = List.merge (fun (a, _, _) (b, _, _) -> Int.compare a b) in
  let ordered = merge first (merge sounds videos) in
  let _, files, failures =
    List.fold_left (fun (kept, files, failures) (_, source, result) ->
      let skip reason = kept, files, (source, reason) :: failures in
      match result with
      | Error reason -> skip reason
      | Ok (file : Keeper_chat_store.attachment) ->
        (match Ids.find_opt file.id kept with
         | Some earlier -> skip (duplicate earlier)
         | None -> Ids.add file.id source kept, file :: files, failures))
      (Ids.empty, [], []) ordered
  in
  List.rev files, List.rev failures

let accepted_files ~admitted files =
  let rec read seen accepted = function
    | [] -> Ok (List.rev accepted)
    | (file : Keeper_chat_store.attachment) :: rest ->
      (match Attachment_store.parse_id file.id with
       | Error (_ : string) ->
         Error "An accepted attachment does not carry a canonical store ID"
       | Ok sha256 ->
         if Ids.mem file.id seen
         then Error "An accepted attachment is repeated"
         else if supported_kind file.mime_type <> Some file.att_type
         then Error "The accepted attachment format is unavailable"
         else read (Ids.add file.id () seen) ((sha256, file) :: accepted) rest)
  in
  if List.length files > List.length admitted
  then Error "Accepted file count exceeds the original operation"
  else read Ids.empty [] files
;;
