(** A Keeper the operator snapshot listed by name but could not turn into a
    row.

    The snapshot builds one row per Keeper name. When a row cannot be built,
    the Keeper still exists -- its name was listed -- so the snapshot reports
    it here instead of leaving it out of [items]. Readers count these next to
    the rows: a Keeper that vanished from the list reads the same as one that
    was never there. *)

type reason =
  | Meta_read_failed of string
      (** The stored metadata did not read; the payload is the store's error. *)
  | Row_raised of string
      (** Building the row raised; the payload is the exception text. *)

type t = {
  name : string;
  reason : reason;
}

(** [{"name", "reason", "detail"}], [reason] one of [meta_read_failed],
    [row_raised]. *)
val to_json : t -> Yojson.Safe.t

(** The key the operator snapshot's [keepers] section carries the list under. *)
val section_field : string

(** Whether the Keeper name list itself read. {!t} reports a Keeper whose
    name was listed; when the list does not read there is no name to report,
    so the [unread] list is empty for that reason and not because every row
    built (#38120). *)
type listing =
  | Not_listed  (** The view did not ask for Keepers. *)
  | Listed
  | Unreadable of string
      (** The Keeper directory did not list; the payload is the store's error. *)

(** The key the [keepers] section carries {!listing} under. *)
val listing_field : string

(** [{"state"}], [state] one of [not_listed], [listed], [unreadable];
    [unreadable] also carries [detail]. *)
val listing_to_json : listing -> Yojson.Safe.t
