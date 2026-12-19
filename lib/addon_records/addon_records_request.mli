(** A read request the package lists for the host: a page of a grant's
    records, a file at a commit, or the next piece of a result too large
    for the frame. *)

module Kind : sig
  type t = Read_records | Read_file | Read_result

  val to_string : t -> string
end

(** Where a page read starts. *)
type position =
  | After of string option
      (** [{"after": cursor}]: the cursor an earlier page ended at, or null
          when the host gave none. *)
  | Since of float
      (** [{"after": null, "since": seconds}]: a first page with no usable
          cursor starts at this Unix time. *)

type t =
  | Read_records of { request_id : string; source_id : string; position : position }
  | Read_file of { request_id : string; source_id : string; commit : string; path : string }
  | Read_result of {
      request_id : string;
      original_request_id : string;
      source_id : string option;  (** as the host named it in the retained result *)
      sha256 : string;
      offset : int;
    }

val kind : t -> Kind.t
val request_id : t -> string
val source_id : t -> string option

val after : position -> string option
(** The [after] field the request carries. *)

val to_json : t -> Yojson.Safe.t
(** The request object, keys in the order Python wrote them:
    [kind, request_id, source_id, after(, since)];
    [kind, request_id, source_id, commit, path];
    [kind, request_id, original_request_id, source_id, sha256, offset]. *)

val of_json : Yojson.Safe.t -> (t, [> Addon_records_errors.log_error ]) result
(** A kept request read back. The fields a request of its kind carries
    must be there with their types; other keys are ignored, as Python
    ignored them. A [since] needs a null [after]. *)
