(** What a package lists through [lane_host_requests] and what it answers
    through [lane_host_result] (RFC operator-quiz §4.4). The request kinds are
    a closed set. A listing with a kind this host does not have, a malformed
    request, a request id listed twice, or a page whose ids do not rise
    above its cursor is refused whole: the host cannot tell which part the
    package meant. *)

type t =
  | Exact_output of Lane_addon_exact.request
  | Read_records of { request_id : string; source_id : string; start : Lane_addon_records.start }
      (** Records of a granted source from [start]: the beginning, after a
          cursor the host gave in an earlier result ([after]), or since a Unix
          time ([since]). A request that names both [after] and [since] is
          malformed. *)
  | Read_file of { request_id : string; source_id : string; commit : string; path : string }
      (** One file's bytes at a commit of a granted repository. *)
  | Read_result of {
      request_id : string; original_request_id : string; source_id : string option;
      sha256 : string; offset : int;
    }
      (** A bounded slice of a result already retained for this same installation,
          original request and source. The advertised SHA alone grants no read. *)
  | Ask of {
      request_id : string; questions : Keeper_ask.question list; context : string option;
      study_notes : Shared_types.Study_notes.t list;
      keeper : Keeper_id.Keeper_name.t option;
    }
      (** Questions to the operator. The request id is the question's id.
          [keeper] is the Keeper the package asks for, by the package's word;
          an absent or null [keeper] asks for nobody in particular. A value
          that is no Keeper name makes the request malformed. *)
  | Withdraw_ask of { request_id : string; ask_id : string; reason : string }
      (** The package no longer needs the answer to its question [ask_id]. *)
  | Web_search of Lane_addon_search_result.request
      (** One secret-free web search (task-2527 E11): the host runs its
          existing provider chain and delivers the search envelope; no
          credential, cache key or provider plan crosses the port. *)
  | Storage of Lane_addon_storage.request
      (** Inline list, read and add operations on separately granted folders. *)

val request_id : t -> string
val to_json : t -> Yojson.Safe.t
(** Exact request identity retained with an oversized result. *)

val listing_of_json : Yojson.Safe.t -> (t list, string) result
(** {!Lane_addon_types.One_answer}: exactly [{"requests": [...]}], in the
    package's order, with no request id twice. *)

val page_of_json : after:string option -> Yojson.Safe.t -> (t list, string) result
(** {!Lane_addon_types.Pages}: exactly [{"requests": [...]}], one page read
    after the cursor [after]. Request ids rise strictly in byte order
    ([String.compare]), the first one above [after]. An empty page ends the
    listing. *)

type first_page = { requests : t list; preparing : bool }

val first_page_of_json : Yojson.Safe.t -> (first_page, string) result
(** The first page of a paged listing may also carry a boolean [preparing].
    True asks the host to list again at the next maintenance pass, even
    when this page is empty. Omission and false end that request. Pages
    with a cursor cannot set or clear it. *)

val listing_arguments : after:string option -> Yojson.Safe.t
(** The [lane_host_requests] arguments: [{}] for the first page, and
    [{"after": id}] for the page after the one whose last request had [id]. *)

val result_arguments : request_id:string -> result:Yojson.Safe.t -> Yojson.Safe.t
(** The [lane_host_result] arguments for one delivered result. *)

val accepted_of_json : Yojson.Safe.t -> (bool, string) result
(** Exactly [{"accepted": bool}]. *)
