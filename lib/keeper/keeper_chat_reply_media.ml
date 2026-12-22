type item =
  { filename : string
  ; title : string option
  ; content_type : string
  ; bytes : string }

type pending =
  { dedup_key : string
  ; filename : string option
  ; title : string option
  ; content_type : string
  ; bytes : string
  }

module By_id = Map.Make (String)

type entry =
  | File of pending
  | Alias of string
  | Omitted
  | Missing of string
  | Over_limit

type batch =
  { entries : entry By_id.t
  ; order_rev : string list
  ; total_bytes : int
  }

let empty = { entries = By_id.empty; order_rev = []; total_bytes = 0 }

let find_file batch key =
  match By_id.find_opt key batch.entries with
  | Some (File file) -> Some file
  | Some (Alias _ | Omitted | Missing _ | Over_limit) | None -> None

let count batch =
  By_id.fold (fun _ entry n ->
    match entry with
    | File _ -> n + 1
    | Alias _ | Omitted | Missing _ | Over_limit -> n)
    batch.entries 0

let has_files batch =
  By_id.exists (fun _ entry ->
    match entry with
    | File _ | Missing _ | Over_limit -> true
    | Alias _ | Omitted -> false)
    batch.entries

(* Visit each content key at its earliest reference. A recovered clip can
   point to a hash that also occurs directly, before or after the clip.
   Removing the visited key from this traversal counts it just once. *)
let ordered batch =
  let rec visit remaining files failures = function
    | [] -> List.rev files, List.rev failures
    | key :: rest ->
      let next = By_id.remove key remaining in
      match By_id.find_opt key remaining with
      | Some (Alias id) -> visit next files failures (id :: rest)
      | Some (File file) -> visit next (file :: files) failures rest
      | Some (Missing reason) -> visit next files (reason :: failures) rest
      | Some Over_limit ->
        visit next files ("reply files exceed the local byte limit" :: failures) rest
      | Some Omitted | None -> visit next files failures rest
  in
  visit batch.entries [] [] (List.rev batch.order_rev)

let refusals batch = snd (ordered batch)

let items ~base_path ~keeper_name batch =
  match fst (ordered batch) with
  | [] -> []
  | (_ :: _ as files) ->
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      let redact =
        Keeper_secret_redaction.snapshot ~base_path ~keeper_name
        |> Keeper_secret_redaction.redact_text
      in
      List.mapi (fun i (file : pending) ->
        let filename =
          Keeper_upload_name.resolve ~redact ~index:(i + 1)
            ~mime_type:file.content_type file.filename
        in
        ({ filename; title = Option.map redact file.title
         ; content_type = file.content_type; bytes = file.bytes } : item)) files)
;;

let record batch key entry =
  let order_rev =
    if By_id.mem key batch.entries then batch.order_rev
    else key :: batch.order_rev
  in
  { batch with entries = By_id.add key entry batch.entries; order_rev }

let add batch incoming =
  let id = incoming.dedup_key in
  match find_file batch id with
  | Some file ->
    (match file.title with
     | Some _ -> batch
     | None -> record batch id (File { file with title = incoming.title }))
  | None ->
    let size = String.length incoming.bytes in
    if size > Attachment_store.max_video_bytes () - batch.total_bytes then
      record batch id Over_limit
    else
      record { batch with total_bytes = batch.total_bytes + size } id (File incoming)

let local_media_url_prefix = "/api/v1/media/"

type resolution = Ready of pending | Excluded | Unavailable of string

let collect batch ~token resolution =
  let reference =
    let token = String.trim token in
    match Attachment_store.parse_id_or_sha256 token with
    | Ok sha -> sha
    | Error _ -> "local:" ^ Agent_core_sha256.(to_hex (digest_string token))
  in
  match resolution with
  | Excluded ->
    (match By_id.find_opt reference batch.entries with
     | None | Some (Missing _) -> record batch reference Omitted
     | Some (File _ | Alias _ | Over_limit | Omitted) -> batch)
  | Unavailable reason ->
    if By_id.mem reference batch.entries then batch
    else record batch reference (Missing reason)
  | Ready item ->
    let batch =
      if String.equal reference item.dedup_key then batch
      else record batch reference (Alias item.dedup_key)
    in
    add batch item

(* Why a file the reply could carry stays behind. *)
type withheld =
  | Not_an_attachment
  | Kept_for_explicit_post of Attachment_store.origin
  | Empty_file
  | Too_large of { bytes : int; limit : int }
  | Not_readable_by_keeper
  | Store_failed
  | Not_stored

(* The reference can be a playback token or a path. Keep it, filenames and
   backing-store error details out of logs and public delivery failures. *)
let explain ~keeper_name = function
  | Kept_for_explicit_post origin ->
    Log.Keeper.info "keeper_chat_reply_media: %s withheld %s file for explicit post"
      keeper_name (Attachment_store.origin_to_string origin);
    Excluded
  | Not_readable_by_keeper -> Excluded
  | Not_an_attachment -> Unavailable "invalid reply attachment id"
  | Empty_file -> Unavailable "empty reply attachment"
  | Too_large { bytes; limit } ->
    Log.Keeper.warn "keeper_chat_reply_media: %s skipped %d bytes over the %d byte reply limit"
      keeper_name bytes limit;
    Unavailable "reply attachment exceeds the local byte limit"
  | Store_failed -> Unavailable "failed to read reply attachment"
  | Not_stored -> Unavailable "reply attachment is no longer stored"

let load_bounded_regular_file ~max_bytes path =
  let rec stat_fd fd =
    match Unix.fstat fd with
    | stat -> Some stat
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> stat_fd fd
    | exception Unix.Unix_error (_, _, _) -> None
  in
  match
    Fs_compat.with_regular_file_opt path (fun fd ->
      match stat_fd fd with
      | None -> None
      | Some stat ->
        if stat.Unix.st_size <= 0 || stat.Unix.st_size > max_bytes then None
        else
          let buf = Buffer.create stat.Unix.st_size in
          let chunk = Bytes.create (min 65536 (max 1 (max_bytes + 1))) in
          let rec drain total =
            let remaining = max_bytes + 1 - total in
            if remaining <= 0 then None
            else
              let to_read = min (Bytes.length chunk) remaining in
              match Unix.read fd chunk 0 to_read with
              | 0 -> if total = 0 then None else Some (Buffer.contents buf)
              | n ->
                if total + n > max_bytes then None
                else (
                  Buffer.add_subbytes buf chunk 0 n;
                  drain (total + n))
              | exception Unix.Unix_error (Unix.EINTR, _, _) -> drain total
              | exception Unix.Unix_error (_, _, _) -> None
          in
          drain 0)
  with
  | Ok (Some (Some bytes)) -> Some bytes
  | Ok (Some None) | Ok None | Error _ -> None

let resolved_env_base_url_opt () =
  match Env_config_core.masc_http_base_url_result () with
  | Ok env_base when String.trim env_base <> "" -> Some (String.trim env_base)
  | Ok _ | Error _ -> None
  | exception Env_config_core.Config_error _ -> None

let resolved_base_url_opt ?base_url () =
  match base_url with
  | Some b when String.trim b <> "" -> Some (String.trim b)
  | Some _ | None -> resolved_env_base_url_opt ()

let effective_port uri =
  match Uri.port uri with
  | Some _ as p -> p
  | None ->
    (match Option.map String.lowercase_ascii (Uri.scheme uri) with
     | Some "http" -> Some 80
     | Some "https" -> Some 443
     | Some _ | None -> None)

let opt_string_ci_eq a b =
  match a, b with
  | Some x, Some y ->
    String.equal (String.lowercase_ascii x) (String.lowercase_ascii y)
  | Some _, None | None, (Some _ | None) -> false

let same_url_origin a b =
  opt_string_ci_eq (Uri.scheme a) (Uri.scheme b)
  && opt_string_ci_eq (Uri.host a) (Uri.host b)
  &&
  match effective_port a, effective_port b with
  | Some pa, Some pb -> Int.equal pa pb
  | Some _, None | None, (Some _ | None) -> false

let extract_local_media_token_from_url ?base_url raw_url =
  let trimmed = String.trim raw_url in
  if String.equal trimmed "" then None
  else
    let uri = Uri.of_string trimmed in
    let origin_allowed =
      match Uri.scheme uri, Uri.host uri with
      | None, None ->
        String.starts_with ~prefix:"/" trimmed
        && not (String.starts_with ~prefix:"//" trimmed)
      | Some _, Some _ ->
        (match resolved_base_url_opt ?base_url () with
         | Some raw_base ->
           let normalized_uri =
             Uri.of_string (Host_address.normalize_loopback_base_url trimmed)
           in
           let normalized_base =
             Uri.of_string (Host_address.normalize_loopback_base_url raw_base)
           in
           same_url_origin uri (Uri.of_string raw_base)
           || same_url_origin normalized_uri normalized_base
         | None -> false)
      | Some _, None | None, Some _ -> false
    in
    if not origin_allowed then None
    else
      let path = Uri.path uri in
      let strip_exact_segment prefix =
        if String.starts_with ~prefix path then
          let rest =
            String.sub path (String.length prefix)
              (String.length path - String.length prefix)
          in
          if String.contains rest '/' then None
          else
            let token = String.trim rest in
            if String.equal token "" then None else Some token
        else None
      in
      match strip_exact_segment Attachment_store.url_prefix with
      | Some token when Result.is_ok (Attachment_store.parse_id token) ->
        Some token
      | Some _ | None ->
        (match strip_exact_segment local_media_url_prefix with
         | Some token when Result.is_ok (Attachment_store.parse_id_or_sha256 token) ->
           Some token
         | Some _ | None -> None)

let load_local_attachment ~base_path ~keeper_name ~title token =
  match Attachment_store.parse_id_or_sha256 (String.trim token) with
  | Error _ -> Error Not_an_attachment
  | Ok sha256 ->
    let store = Attachment_store.create ~base_path in
    (match Attachment_store.get_meta_by_sha256 store ~sha256 with
     | Ok (Some (meta : Attachment_store.meta)) ->
       (* Implicit reply-stream uploads may only ship model-generated artifacts
          readable by this keeper. Tool captures, user uploads, and inbound
          connector images stay behind explicit gated [keeper_surface_post] calls so
          private screenshots and inbound images are never silently uploaded. *)
       (match meta.origin with
        | (Attachment_store.User_upload
          | Attachment_store.Tool_capture
          | Attachment_store.Connector_inbound) as origin ->
          Error (Kept_for_explicit_post origin)
        | Attachment_store.Model_generated ->
          let limit =
            match meta.kind with
            | Attachment_store.Video -> Attachment_store.max_video_bytes ()
            | Image | Audio | Document -> Attachment_store.max_bytes ()
          in
          if not (Attachment_store.is_canonical_mime meta.mime_type) then Error Store_failed
          else if meta.bytes <= 0 then Error Empty_file
          else if meta.bytes > limit then Error (Too_large { bytes = meta.bytes; limit })
          else
            (match
               Attachment_store.can_keeper_read store ~keeper:keeper_name
                 ~id_or_sha256:meta.sha256
             with
             | Error _ -> Error Store_failed
             | Ok false ->
               (* A durable file can only have disappeared between reads.
                  On an ephemeral file, distinguish a missing permission
                  from a pin whose storage could not be read. *)
               (match meta.retention with
                | Attachment_store.Durable -> Error Not_stored
                | Ephemeral _ ->
                  match Attachment_store.check_ephemeral_pin store
                          ~keeper:keeper_name ~sha256:meta.sha256 with
                  | Error _ -> Error Store_failed
                  | Ok false -> Error Not_readable_by_keeper
                  | Ok true -> Error Store_failed)
             | Ok true ->
               (match Attachment_store.get_bytes_by_sha256 store ~sha256:meta.sha256 with
                | Error _ -> Error Store_failed
                | Ok None -> Error Not_stored
                | Ok (Some bytes) when String.length bytes = 0 -> Error Empty_file
                | Ok (Some bytes) when String.length bytes <> meta.bytes -> Error Store_failed
                | Ok (Some bytes) ->
                  let filename =
                    match meta.filename with
                    | Some name when String.trim name <> "" ->
                      (* Deduplication keeps the first stored filename, which
                         may still name a playable clip on the server. *)
                      (match Voice_bridge_core.clip_of_path name with
                       | Some (token, format) when Voice_bridge_core.is_audio_token token ->
                         Some (Voice_bridge_core.clip_attachment_filename format)
                       | Some _ | None -> Some name)
                    | Some _ | None -> None
                  in
                  Ok
                    { dedup_key = meta.sha256
                    ; filename
                    ; title
                    ; content_type = meta.mime_type
                    ; bytes
                    })))
     | Error _ -> Error Store_failed
     | Ok None -> Error Not_stored)

(* Never copy a store path or a playback token into the delivery error. *)
let read_attachment ~base_path ~keeper_name ~title token =
  match Systhread_host.run ~label:__FUNCTION__ (fun () ->
    load_local_attachment ~base_path ~keeper_name ~title token) with
  | Ok item -> Ready item
  | Error withheld -> explain ~keeper_name withheld

(* A provider can emit a media delta, a typed attachment and an image
   block for the same file. Reuse this attempt's authorized bytes. *)
let reply_attachment ~batch ~base_path ~keeper_name ~title token =
  let existing =
    match Attachment_store.parse_id_or_sha256 (String.trim token) with
    | Ok sha -> find_file batch sha
    | Error _ -> None
  in
  match existing with
  | Some found -> Ready { found with title }
  | None -> read_attachment ~base_path ~keeper_name ~title token

let load_local_audio_clip ~batch ~base_path ~keeper_name ~message_text token =
  let token = String.trim token in
  let title =
    let trimmed = String.trim message_text in
    if String.equal trimmed "" then None else Some trimmed
  in
  if not (Voice_bridge_core.is_audio_token token) then
    match Attachment_store.parse_id_or_sha256 token with
    | Ok _ -> reply_attachment ~batch ~base_path ~keeper_name ~title token
    | Error _ -> Unavailable "invalid voice clip reference"
  else
    let dir =
      Filename.concat
        (Common.masc_dir_from_base_path ~base_path)
        Voice_bridge_core.audio_dirname
    in
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      match Voice_bridge_core.find_clip ~dir ~token with
      | None -> Unavailable "voice clip is no longer stored"
      | Some (path, format) ->
        match load_bounded_regular_file ~max_bytes:(Attachment_store.max_bytes ()) path with
        | None -> Unavailable "failed to read voice clip within the local byte limit"
        | Some bytes ->
          (* The voice tool can also emit the same recording as an
             attachment. Use the store's content identity for both forms. *)
          let dedup_key = Agent_core_sha256.(to_hex (digest_string bytes)) in
          Ready
            { dedup_key
            ; filename = Some (Voice_bridge_core.clip_attachment_filename format)
            ; title
            ; content_type = Voice_bridge_core.clip_content_type format
            ; bytes })

(* Approval authorizes the pending action, not an extra file share. No bytes
   or attachment identifiers survive this run for an automatic replay. *)
let status_text ~has_files kind =
  let status = Keeper_chat_blocks.status_kind_connector_text kind in
  match kind, has_files with
  | Keeper_chat_blocks.Awaiting_gate_approval, true ->
    status ^ "\n첨부 파일은 보내지 않았습니다. 작업을 승인해도 파일은 자동으로 전송되지 않습니다."
  | Awaiting_gate_approval, false | Continuation_checkpoint, _ -> status
;;

type loss = Not_sent | Unconfirmed
type 'error missing = { first : 'error; refused : bool; unknown : bool }

let missing prior evidence error =
  let prior = Option.value prior ~default:{ first = error; refused = false; unknown = false } in
  Some (match evidence with
    | Not_sent -> { prior with refused = true }
    | Unconfirmed -> { prior with unknown = true })
;;

let settle_files ~body ~tell missing delivery =
  match missing with
  | None -> delivery
  | Some { first; refused; unknown } ->
    let untold = match delivery with Ok () -> Error first | Error _ -> delivery in
    if not body then untold
    else
      let content =
        (if refused then ["전송되지 않은 첨부 파일이 있습니다."] else [])
        @ (if unknown then ["전송 여부를 확인하지 못한 첨부 파일이 있습니다."] else [])
        |> String.concat "\n"
      in
      match tell ~content with Ok () -> delivery | Error _ -> untold
;;
