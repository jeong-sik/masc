(* See [keeper_chat_slack_media.mli]. *)

module Blocks = Keeper_chat_slack_blocks
module Files = Keeper_chat_reply_media
module Laws = Connector_laws
module Left_out = Keeper_chat_left_out
module Post = Keeper_chat_slack_post
module Receipt = Keeper_chat_slack_receipt
module Upload = Connector_upload

type share =
  on_sharing:(Slack_rest_client.post_state -> unit) ->
  Slack_rest_client.upload_file_spec list ->
  (string list, Slack_rest_client.upload_failure) result

type t =
  { keeper_name : string
  ; base_path : string option
  ; base_url : string option
  ; mutable blocks : Blocks.described_block list  (* newest first *)
  ; mutable files : Files.batch
  ; mutable private_refs : string list
  ; mutable missing : Post.error option
  ; mutable untold : Post.error option
  ; mutable left_out : Left_out.t
  }

let create ~keeper_name ?base_path ?base_url () =
  { keeper_name
  ; base_path
  ; base_url
  ; blocks = []
  ; files = Files.empty
  ; private_refs = []
  ; missing = None
  ; untold = None
  ; left_out = Left_out.empty
  }
;;

(* ------------------------------------------------------------------ *)
(* What the run adds *)

let blocks t = List.rev t.blocks
let private_refs t = t.private_refs
let add_block t block = t.blocks <- block :: t.blocks
let hide t reference = t.private_refs <- reference :: t.private_refs
let keep_private t sha256 = hide t (Attachment_store.id_of_sha256 sha256)

let add_file t reference load =
  let resolution =
    match t.base_path with
    | None -> Files.Unavailable "reply attachment store unavailable"
    | Some base_path -> load ~batch:t.files ~base_path
  in
  t.files <- Files.collect t.files reference resolution
;;

let attachment t ~title sha256 =
  keep_private t sha256;
  add_file t (Files.Stored sha256) (fun ~batch ~base_path ->
    Files.reply_attachment ~batch ~base_path ~keeper_name:t.keeper_name ~title sha256)
;;

let voice t ~message_text token =
  hide t token;
  let reference = Files.audio_reference token in
  add_file t reference (fun ~batch ~base_path ->
    Files.load_local_audio_clip ~batch ~base_path ~keeper_name:t.keeper_name ~message_text
      reference)
;;

(* A file of this server is uploaded. Any other address can only be shown. *)
let at_url t ~title ~external_block url =
  match Files.extract_local_media_token_from_url ?base_url:t.base_url url with
  | Some sha256 -> attachment t ~title sha256
  | None -> Option.iter (add_block t) (external_block ())
;;

let image t ~caption url =
  at_url t ~title:caption url ~external_block:(fun () ->
    Blocks.external_image_block ~url ~caption)
;;

let generated t ~media_type url =
  at_url t ~title:None url ~external_block:(fun () ->
    match
      Option.map Attachment_store.media_kind_of_mime (Attachment_store.mime_of_string media_type)
    with
    | Some Attachment_store.Image -> Blocks.external_image_block ~url ~caption:None
    | Some (Attachment_store.Audio | Attachment_store.Video | Attachment_store.Document)
    | None -> None)
;;

let link t ~url ~title ~description =
  add_block t
    { Blocks.wire = Blocks.link_block_json ~url ~title ~description
    ; shown =
        Keeper_chat_review.Link
          { destination = Keeper_chat_review.destination url; title; description }
    }
;;

let drop_files t ~because =
  let count = Files.count t.files in
  if count > 0
  then
    Log.Keeper.info "keeper_chat_slack: %s drops %d reply files: %s" t.keeper_name count
      because;
  t.files <- Files.empty;
  t.missing <- None
;;

let restart t (boundary : Keeper_chat_review.restart) =
  let because =
    match boundary with
    | New_run -> "a new run started before this one finished"
    | New_attempt -> "the runtime attempt restarted"
  in
  t.blocks <- [];
  t.private_refs <- Keeper_chat_review.retained_refs boundary t.private_refs;
  drop_files t ~because
;;

(* ------------------------------------------------------------------ *)
(* Sending the files *)

let missing t = t.missing
let untold t = t.untold
let unread_files t = List.length (Files.refusals t.files)
let note_missing t error = if Option.is_none t.missing then t.missing <- Some error

let note_failure t ~required error =
  if required
  then note_missing t error
  else if Option.is_none t.untold
  then t.untold <- Some error
;;

let prepare t ~prepare_files =
  match t.base_path with
  | None -> Ok []
  | Some base_path -> prepare_files ~base_path ~keeper_name:t.keeper_name t.files
;;

let leave_out t (report : Upload.t) =
  t.left_out <- Left_out.files t.left_out report.status ~count:report.count
;;

(* The files that can be sent, once every file that cannot is recorded. *)
let ready_files t ~record ~required (prepared : Files.preparation Lazy.t) =
  List.iter
    (fun reason ->
       note_failure t ~required (Post.Other reason);
       t.left_out <- Left_out.unread t.left_out;
       record (Upload.refused Upload.Slack ~required))
    (Files.refusals t.files);
  match Lazy.force prepared with
  | Ok ready -> ready
  | Error failure ->
    note_failure t ~required (Post.Other failure.detail);
    List.iter
      (fun report ->
         record report;
         leave_out t report)
      (Upload.unprepared_slack ~required ~count:failure.count);
    []
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      List.iter record (Upload.unprepared_slack ~required ~count:(Files.count t.files)));
    Printexc.raise_with_backtrace exn backtrace
;;

let spec (item : Files.item) : Slack_rest_client.upload_file_spec =
  { filename = item.filename
  ; title = item.title
  ; content_type = item.content_type
  ; bytes = item.bytes
  }
;;

let send_group (share : share option) ~in_flight = function
  | Laws.Upload_refused (file, error) ->
    (file, []), Error (Slack_rest_client.Staging_failed error)
  | Laws.Upload_batch (first, rest) ->
    let outcome =
      match share with
      | None ->
        Error (Slack_rest_client.Staging_failed (Post.Other "upload transport unavailable"))
      | Some share ->
        share (first :: rest) ~on_sharing:(function
          | Slack_rest_client.In_flight -> in_flight := true
          | Slack_rest_client.Rejected_429 -> in_flight := false)
    in
    (first, rest), outcome
;;

let interrupted_group ~required ~in_flight = function
  | Laws.Upload_refused _ -> Upload.refused Upload.Slack ~required
  | Laws.Upload_batch (first, rest) ->
    Upload.interrupted Upload.Slack ~required ~files:(first, rest) ~in_flight
;;

let rec send_groups t ~share ~record ~required ~uploaded = function
  | [] -> uploaded
  | group :: rest ->
    let in_flight = ref false in
    (match send_group share ~in_flight group with
     | files, outcome ->
       let report = Upload.slack ~required ~files outcome in
       record report;
       leave_out t report;
       (match outcome with
        | Ok _ -> send_groups t ~share ~record ~required ~uploaded:true rest
        | Error
            ( Slack_rest_client.Staging_failed error
            | Slack_rest_client.Sharing_failed error ) ->
          Log.Keeper.warn "keeper_chat_slack: file delivery failed (%s)"
            (Format.asprintf "%a" Post.pp_error error);
          note_failure t ~required error;
          send_groups t ~share ~record ~required ~uploaded rest)
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       Eio.Cancel.protect (fun () ->
         record (interrupted_group ~required ~in_flight:!in_flight group);
         List.iter
           (fun group -> record (interrupted_group ~required ~in_flight:false group))
           rest);
       Printexc.raise_with_backtrace exn backtrace)
;;

let send_files t ~share ~receipt ~on_upload ~required ~preview ~before_send prepared =
  let record report =
    Receipt.await receipt preview;
    Receipt.uploaded receipt report;
    on_upload report
  in
  let ready = ready_files t ~record ~required prepared in
  t.files <- Files.empty;
  let groups = Slack_rest_client.upload_groups (List.map spec ready) in
  match before_send () with
  | () -> send_groups t ~share ~record ~required ~uploaded:false groups
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      List.iter
        (fun group -> record (interrupted_group ~required ~in_flight:false group))
        groups);
    Printexc.raise_with_backtrace exn backtrace
;;

let settle t ~reviewed ~files_only ~body_complete ~tell delivery =
  Left_out.settle t.left_out ~reviewed ~files_only ~body_complete ~untold_error:t.untold
    ~tell delivery
;;
