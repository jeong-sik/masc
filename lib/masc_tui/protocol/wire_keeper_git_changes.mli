(** Strict wire codec for Keeper git checkout discovery and checkout-grouped
    changed files:
    - [GET /api/v1/git/checkouts?keeper=<k>]
    - [GET /api/v1/git/changes?keeper=<k>&path=<folder>]

    All variants are closed sums and every decoder returns [Error] on unknown
    variants, missing fields, or malformed payloads without silent defaults. *)

val checkouts_path : keeper:string -> string
(** [GET /api/v1/git/checkouts?keeper=<k>] path. *)

val changes_path : keeper:string -> folder:string -> string
(** [GET /api/v1/git/changes?keeper=<k>&path=<folder>] path. *)

type work_folder_head =
  | Branch of string
  | Detached
  | Unread

type work_folder = {
  path : string;  (** Empty string for the Keeper's root checkout. *)
  head : work_folder_head;
}

type work_folders = {
  folders : work_folder list;
  complete : bool;  (** [false] when more checkouts may exist past the scan limit. *)
}

type change_kind =
  | Added
  | Modified
  | Deleted
  | Type_changed

type uncommitted_kind =
  | Tracked of change_kind
  | New_file
  | Unmerged
  | Repository

type 'kind changed_file = {
  path : string;
  change : 'kind;
}

type 'kind changed_files = {
  files : 'kind changed_file list;
  total : int;  (** Including rows past the server's list cap. *)
  withheld : int;  (** Names withheld by the server, in neither list nor [total]. *)
}

type committed_changes =
  | Since_fork of {
      default_branch : string;
      fork : string;
      changes : change_kind changed_files;
    }
  | Nothing_shared of { default_branch : string }
  | Fork_not_fetched of { default_branch : string }
      (** The checkout is shallow and does not hold where the two parted. *)
  | Since_unknown

type folder_changes = {
  root : string;  (** Checkout root relative to the Keeper's root; empty for root. *)
  uncommitted : uncommitted_kind changed_files;
  committed : committed_changes;
}

val equal_work_folder_head : work_folder_head -> work_folder_head -> bool
val equal_change_kind : change_kind -> change_kind -> bool
val equal_uncommitted_kind : uncommitted_kind -> uncommitted_kind -> bool

(** A checkout is named once per scan. The Keeper's own root is [""].
    Paths in both file sections are Keeper-relative, below [root]. *)
val decode_work_folders : Yojson.Safe.t -> (work_folders, string) result
val decode_folder_changes : Yojson.Safe.t -> (folder_changes, string) result
