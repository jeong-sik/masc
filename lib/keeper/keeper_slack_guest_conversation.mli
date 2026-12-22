(** A Slack guest's conversation with a Keeper, kept by masc (RFC
    a-keeper-answers-its-slack-guests §3.5).

    A guest walk keeps no session, turn log or checkpoint of its own, so the
    next walk knows what was said only because masc keeps it here. A
    conversation is one guest's: in a channel it is that guest's exchanges in
    one Slack thread, so two guests in one thread each see only their own in
    their walks. A direct-message channel is one conversation: only the guest
    and the Keeper write there.

    Each conversation is one JSONL file,
    [<keepers runtime dir>/<engine_name>/slack-guests/conversations/<file_stem>.jsonl].
    A row is one exchange,
    [{"guest":{"text":...,"ts":...},"keeper":{"text":...,"ts":...}}]: a
    guest's message with the Keeper's answer. One append writes one row, so a
    crash cannot keep a question without its answer: an append it cuts short
    is a fragment with no line break, which no read returns and the next
    append removes. Revocation preserves the file on disk. A later grant
    starts a new conversation even for the same person in the same thread. *)

type thread =
  | Thread of string  (** The [ts] of the thread's root message. *)
  | Direct_message  (** The whole direct-message channel. *)

(** The guest who wrote. *)
type sender =
  { team : Authz_types.Slack_team_id.t
        (** The guest's own workspace: in Slack Connect not the channel's. *)
  ; user : Authz_types.Slack_user_id.t
  }

(** Which conversation. Only {!key} builds one, so every field is checked. *)
type key = private
  { engine_name : string  (** The Keeper, by the name its directory has. *)
  ; team_id : string  (** The Slack workspace of the channel. *)
  ; channel_id : string
  ; thread : thread
  ; sender : sender
  ; grant_id : Authz_types.Slack_guest_grant_id.t option
  }

type key_error =
  | Invalid_engine_name of string
      (** Not a Keeper name ({!Keeper_id.Keeper_name.of_string}). *)
  | Invalid_team_id of Authz_id.error  (** Not a Slack id ({!Authz_types.Slack_team_id}). *)
  | Invalid_channel_id of Authz_id.error
      (** Not a Slack id ({!Authz_types.Slack_channel_id}). *)
  | Invalid_thread_ts of string
      (** The root [ts] is not a portable name ({!Safe_identifier.is_portable_name}). *)

val key_error_to_string : key_error -> string

(** Refuses an empty or blank field, and one with a byte the Keeper-name,
    Slack-id or portable-name grammar does not take. *)
val key
  :  engine_name:string
  -> team_id:string
  -> channel_id:string
  -> thread:thread
  -> sender:sender
  -> (key, key_error) result

val for_grant : key -> grant_id:Authz_types.Slack_guest_grant_id.t -> key
(** Scope a checked Slack address to the recorded invitation. Only an
    unscoped key can address the legacy conversation file. *)

(** The first 16 hexadecimal digits of the SHA-256 of the fields, each
    written with its length in front: the Keeper, the workspace and the
    channel, the thread's tag before its root [ts], then the guest's
    workspace and user and the grant ID when present. Distinct keys have different
    encodings. *)
val file_stem : key -> string

(** [<keepers runtime dir>/<engine_name>/slack-guests]: the folder of a
    Keeper's guest state. Its conversations are under [conversations/], and
    a guest walk's base under [walks/]. [engine_name] is not checked here. *)
val guests_dir : base_path:string -> engine_name:string -> string

val path : base_path:string -> key -> string

(** One Slack message. Only {!turn} makes one, so [text] is never blank: an
    exchange becomes a user and an assistant message of a walk, and an empty
    text is sent as an empty text block, which a provider refuses. A Slack
    message that only carries a file has the text [""]. *)
type turn = private
  { text : string  (** Not blank. *)
  ; ts : string  (** The Slack [ts] of the message. *)
  }

(** Why {!turn} refused. *)
type turn_error = Blank_text  (** [text] is empty or white space only ({!String.trim}). *)

val turn_error_to_string : turn_error -> string
val turn : text:string -> ts:string -> (turn, turn_error) result

(** A guest's message and the Keeper's answer to it. *)
type exchange =
  { guest : turn
  ; keeper : turn
  }

(** Why a row is not an exchange. *)
type row_error =
  | Not_json of string
  | Not_an_exchange
      (** JSON, but not an object of exactly [guest] then [keeper], each an
          object of exactly [text] then [ts], each a string. *)
  | Invalid_turn of turn_error
      (** The shape of an exchange, with a turn {!turn} refuses. *)

val row_error_to_string : row_error -> string

(** The newest row a walk back reached that is not an exchange. *)
type bad_row =
  { offset : int  (** The byte of the file where the row starts. *)
  ; error : row_error
  }

(** Why an append did not finish. *)
type write_failure =
  | Append_failed of
      { error : Fs_compat.private_jsonl_append_error
          (** [Durable_jsonl_append_failed] names any rollback that failed
              too, so a refused append is told from one whose bytes may
              remain. *)
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
          (** Closing the descriptor failed as well. *)
      }
  | Io_failed of string
      (** Fs_compat raised [Unix_error] or [Sys_error] before it wrote:
          making the directories, opening or inspecting the file. *)

type error =
  | Write_failed of
      { path : string
      ; failure : write_failure
      }
  | Read_failed of
      { path : string
      ; detail : string
      }

val error_to_string : error -> string

(** Appends [exchange] as one row in one durable locked append. The file and
    its directories are created as needed, the file as [0o600]. *)
val append : base_path:string -> key -> exchange -> (unit, error) result

(** The end of a conversation, as {!recent} walks back to it. *)
type recent =
  { exchanges : exchange list
        (** Oldest first. It starts with a guest's message, and messages
            alternate between the guest and the Keeper. *)
  ; stopped_at : bad_row option
        (** The row that stopped the walk back. It and every row older than
            it are left out, so [exchanges] has no gap; the caller decides
            how to report it. [None] when a bound or the first row ended the
            walk. *)
  }

(** The newest exchanges, walking back from the last row: at most
    [max_exchanges] of them, and at most [max_bytes] together, counting each
    exchange as the bytes of its row with the line break. An exchange is
    never cut: one that does not fit is left out with every exchange older
    than it. A row that is not an exchange stops the walk the same way and
    is [stopped_at]; rows older than the result are not decoded. A missing
    conversation, or a bound below 1, is no exchange.

    Only the last [max_bytes] bytes of the file are read, unless the file
    ends with an append a crash cut short and the bytes before that fragment
    reach past the window; then the whole file is read, so the fragment does
    not shrink the result. A failed read is {!Read_failed}. *)
val recent
  :  base_path:string
  -> key
  -> max_exchanges:int
  -> max_bytes:int
  -> (recent, error) result
