(** The records of the operations not ended yet, one JSON file each in a
    folder the app owns (RFC-native-keeper-chat-clients D3). The app saves
    a record before its first POST and when the runner says it changed, and
    removes it when the operation ends. On start it loads records for the configured destination and
    restores each ([Chat_operation.restore]). A port of the Swift client's
    OperationStore. *)

type t

val make : Eio.Fs.dir_ty Eio.Path.t -> Settings.destination -> t
(** The destination's private subdirectory. The first save makes it, mode
    0700. Unscoped files left at the root are not loaded or removed. *)

val file_name : request_id:string -> string
(** The file a record goes to: the BLAKE2b-256 hex of its request id and
    [.json]. The id is a string from the app, and this keeps any id,
    ["../x"] included, to one plain name inside the folder. *)

val save : t -> Masc_desktop_chat.Chat_operation.record -> (unit, string) result
(** Writes the record whole, mode 0600: the body is the message. *)

val remove : t -> request_id:string -> (unit, string) result
(** Removes the record of [request_id]. A record already gone is fine: the
    operation has ended either way. *)

(** Why a record file was left where it is. *)
type problem =
  | Not_a_record of string  (** Not one JSON value of the record's shape, with the reader's words. *)
  | Under_another_name of string  (** The record of this request id, under the name another id makes. *)
  | Not_read of string  (** The file could not be read, with Eio's words. *)

type unreadable = {
  name : string;
  problem : problem;
}

type loaded = {
  records : Masc_desktop_chat.Chat_operation.record list;  (** By file name. *)
  unreadable : unreadable list;  (** Record files that stay where they are, each with why. *)
}

val load : t -> (loaded, string) result
(** Every record in the folder; none when the folder is missing. A file
    that does not read is listed with why and the others still load: only
    a folder that cannot be listed fails. Files that [file_name] cannot make
    (a temporary file of a write) are not records. *)
