(** Slack message geometry. The inbound document and the outbound block
    budget walk the same tree. Only a layout and a container can wrap one
    another. A row is read left to right as on Slack mobile.

    https://docs.slack.dev/reference/block-kit/blocks/layout-block/
    https://docs.slack.dev/reference/block-kit/blocks/container-block/ *)

type t = private
  | Leaf of { path : string; block : Yojson.Safe.t }
  | Layout of { label : string option; children : t list; fallback : t list }
  | Container of { title : Yojson.Safe.t; subtitle : Yojson.Safe.t option;
                   icon : Yojson.Safe.t option; children : t list }

val read : Yojson.Safe.t -> (t, string) result
(** One block of a message, on its own, so a malformed group does not hide
    its siblings. Never read a layout's fallback a second time. *)

val message_block_count : Yojson.Safe.t list -> (int, string) result
(** Validate the message structure before enqueue or file upload. The
    count includes group headers and all nested blocks. Check fallback
    block types without counting this alternative view. Also check the
    shared text and chart budgets across blocks, including formatted cells.
    Check message-specific text, image, card, plan and rich text structure.
    Slack remains authoritative for the remaining fields. *)

val find_action_id : (string -> bool) -> Yojson.Safe.t -> string option
(** Look through every field, including nested accessories, fallback blocks
    and repeated keys. Never read button values as action IDs. *)
