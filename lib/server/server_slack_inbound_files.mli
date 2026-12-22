(** The files a person posted with a Slack message, read when the turn
    starts (RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.5).

    The gateway answers Slack within its 3-second window and puts only each
    file's metadata on the operation. The turn downloads the files with the
    app's bot token, stores them, and hands them on the way a dashboard
    upload arrives: images as images, documents and text as documents,
    sounds as audio, and videos as a stored reference. For a HEIC or HEIF
    picture it reads Slack's preview image, asked for with [files.info]. It
    asks [files.info] first about a file the event gave no URL for, as a
    Slack Connect event does, unless the event's type already says the turn
    will not read it. A file it does not read gets one line saying why. *)

type failure =
  | Not_a_slack_turn  (** The operation's continuation is not Slack. *)
  | Token_unavailable of string
      (** No bot token for this channel: the app is gone, or the binding
          no longer names this Keeper. *)
  | Details_unavailable of string
      (** The event gave no private URL, and [files.info] did not answer:
          Slack's error code, or what the request met. *)
  | No_download_url  (** Neither the event nor [files.info] gave a private URL. *)
  | Unreadable_format
      (** Not an image the model takes, a document, text, a sound or a
          video; a MIDI score is not read either. The turn does not download
          a file whose declared type says so, and does not store one whose
          bytes show it. *)
  | No_preview_image
      (** A HEIC or HEIF picture whose [files.info] named no thumbnail, or
          whose thumbnail's bytes are no image. *)
  | Download_failed of string  (** What the request answered. *)
  | Size_mismatch
      (** A positive original file size disagreed with the download or
          with [files.info]. The original size never describes a preview. *)
  | Deadline_exceeded
      (** The message's files share one request timeout; it ran out. *)
  | Login_page
      (** Slack answered [200 text/html]: a web page, not the file. *)
  | Over_message_budget of { size : int option; left : int }
      (** A message's images share [vision.max_image_bytes]; its documents,
          its sounds and its videos each share one store upload of their
          kind. The files before this one left [left] bytes. *)
  | Same_bytes_as of string
      (** An earlier file of the message, by Slack file ID, had the same
          bytes; the turn reads them once. *)
  | Not_stored of string  (** The attachment store refused the bytes. *)

val reason : failure -> string
(** Fixed public messages, with file IDs and sizes where applicable. *)

type loaded =
  { files : Keeper_chat_store.attachment list
  ; failures : (Keeper_chat_operation_payload.slack_file * failure) list
  }

val slack_file_of_object : Slack_file_object.t -> Keeper_chat_operation_payload.slack_file
(** What an operation keeps of a Slack file object. A blank string, a
    negative size and an absent field are [None]. *)

val load
  :  base_path:string
  -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> keeper_name:string
  -> Keeper_chat_operation_payload.decoded_source
  -> loaded
(** Downloads the source's Slack files with the token of [keeper_name]'s own
    app ({!Server_slack_delivery_token.await}). The installation and the
    original writer's access are rechecked for each attempt, redirect and download
    result before retaining the bytes. Every file shares one
    deadline, so the sounds are read after the other files and the videos
    last; files of one kind keep the order they were posted in. Each failure
    is also logged as a warning, with the file's ID and declared type. *)

module For_testing : sig
  val resolve
    :  token:(unit -> (string, string) result)
    -> describe:(token:string -> file_id:string -> (Slack_file_object.t, failure) result)
    -> download:
         (token:string
          -> url:string
          -> max_bytes:int
          -> (Slack_rest_client.downloaded_file, failure) result)
    -> store:Attachment_store.t
    -> created_by:string
    -> Keeper_chat_operation_payload.slack_file list
    -> loaded
end
