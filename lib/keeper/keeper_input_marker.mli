(** The mark the host puts at the start of every line it writes into a
    Keeper's user message (RFC every-keeper-input-lands-in-one-inbox §4.7.1).

    The mark is [§] and the first twelve hex digits of
    HMAC-SHA256(host key, the turn's head operation id). The host key is a
    random file only the host reads, so a writer cannot compute the mark of
    the turn that will carry their words. The same operation has the same
    mark on every run, so a turn that continues from a checkpoint or a Gate
    names the mark its original user message carries. The mark is announced
    in the Admitted Request Source and grants no authority. *)

val file_name : string
(** [keeper_input_marker.key], in the workspace's [.masc] folder. *)

type key

type error =
  | Malformed of { path : string; detail : string }
      (** The file is there but holds no key. It is left as it is: the
          operator removes it to make a new key. *)
  | Store_failed of { path : string; detail : string }
      (** The file or its folder could not be read or written. *)

val error_to_string : error -> string

val load_or_create : dir:string -> (key, error) result
(** The key in [dir]/{!file_name}. When the file is absent or empty, 32
    random bytes are written to it as hex, mode 0600, under the file's lock:
    two callers that both find no key get the same new key. A key in the
    file is never replaced. *)

type t

val of_operation : key -> Keeper_chat_operation.Operation_id.t -> t

val to_string : t -> string
(** [§] and twelve lowercase hex digits. *)

val equal : t -> t -> bool

val mark_lines : t -> string -> string
(** [text] cut at every {!Keeper_line_break} line break and joined with
    [\n], each line that is not empty opened with the mark and a space. Only
    host-written text goes through here. *)

val mark_line : t -> string -> string
(** One line that opens with host words and may carry a writer's words
    after them, such as a quoted line. Its line breaks become spaces first,
    so the writer's words cannot open a line of their own. *)
