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

let media_type value =
  match String.index_opt value ';' with
  | None -> String.lowercase_ascii (String.trim value)
  | Some index -> String.lowercase_ascii (String.trim (String.sub value 0 index))
;;

let kind_of_format format =
  let open Attachment_store in
  match format with
  | Image_png | Image_jpeg | Image_webp | Image_gif ->
    if Result.is_ok (Keeper_vision_tool.validate_media_type (mime_to_string format))
    then Some Image else None
  | Audio_midi -> None
  | Document _ | Text _
  | Audio_mpeg | Audio_wav | Audio_ogg | Audio_mp4 | Audio_webm
  | Video_mp4 | Video_webm | Video_quicktime -> Some (media_kind_of_mime format)

let expected = function
  | None -> Some Document
  | Some value when String.equal (media_type value) "application/octet-stream" -> Some Document
  | Some value -> Option.bind (Attachment_store.mime_of_string value) kind_of_format

let observed bytes =
  match Attachment_store.sniff_mime bytes with
  | None -> Some Document
  | Some format -> kind_of_format format

(* Under the shared message deadline, serve text and still images first. *)
let rank = function Image | Document -> 0 | Audio -> 1 | Video -> 2

let store ~store ~created_by ~max_bytes ?declared_mime ?filename bytes =
  Systhread_host.run ~label:__FUNCTION__ (fun () ->
    Attachment_store.put ~max_bytes ?declared_mime ?filename
      ~origin:Attachment_store.Connector_inbound ~created_by
      ~retention:Attachment_store.Durable store ~bytes)

module Ids = Map.Make (String)

let collect ~budget ~kind ~read ~duplicate inputs =
  let jobs =
    List.mapi (fun index item -> rank (kind item), index, item) inputs
    |> List.stable_sort (fun (a, _, _) (b, _, _) -> Int.compare a b)
  in
  let _, _, results =
    List.fold_left (fun (budget, spent, results) (_, index, input) ->
      let source, result = read budget input in
      let budget, spent =
        match result with
        | Error _ -> budget, spent
        | Ok (file : Keeper_chat_store.attachment) ->
          if Ids.mem file.id spent then budget, spent
          else spend budget file.att_type file.size, Ids.add file.id () spent
      in
      budget, spent, (index, source, result) :: results)
      (budget, Ids.empty, []) jobs
  in
  let ordered = List.sort (fun (a, _, _) (b, _, _) -> Int.compare a b) results in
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
