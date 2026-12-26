(** Immutable submitted evidence and its persistence, judge-transport and
    metadata representations. Acquisition and storage stay with the store. *)

type request_header = {
  id : string;
  task_id : string;
  worker : string;
  created_at : float;
}

type evidence_read_failure =
  | Evidence_missing
  | Evidence_not_regular_file
  | Evidence_outside_worker_playground
  | Evidence_invalid_utf8
  | Evidence_symbolic_link
  | Evidence_changed_during_read
  | Evidence_read_error of string
  | Too_large of
      { cap : int
      ; at_least : int
      (** The source is over the ceiling a text artifact is read under. It was
          not read past [cap] + 1 bytes: [at_least] is the size the reader
          could name, the exact file size where the host could stat it and
          [cap] + 1 where a sandbox reader only returned the bytes it was
          asked for. *)
      }
  | Storage_failed of string
      (** The harness could not store a text too large for the record. The
          producer's file is not at fault. *)

type collaboration_kind = Board_source | Task_source

type binary_format =
  | Bmp_png
  | Bmp_jpeg
  | Bmp_jpg
  | Bmp_gif
  | Bmp_webp
  | Bmp_pdf
  | Bmp_wav
  | Bmp_mp3
  | Bmp_ogg
  | Bmp_flac
  | Bmp_mp4
  | Bmp_zip
  | Bmp_avif
  | Bmp_ico
  | Bmp_woff
  | Bmp_woff2
  | Bmp_ttf
  | Bmp_otf
  | Bmp_webm
  | Bmp_raw of string
      (** A persisted format word this build does not adopt as binary.
          Carried losslessly so an unknown word never becomes a known
          format; producers only mint the constructors above it. *)

val binary_format_to_string : binary_format -> string
val binary_format_of_string : string -> binary_format option
(** Strict parse of a format word. [None] for a word this build does not
    adopt as binary. *)

val binary_format_of_word : string -> binary_format
(** Total persisted-word decode: a known word, or [Bmp_raw] otherwise. *)

(** Submitted files a check run did not see, named as submitted,
    [artifact:<path>]. There is at least one. *)
type unchecked = Unchecked of string * string list

val unchecked_files : unchecked -> string list

(** Whether the files a check run saw are submitted as it saw them. masc packs
    the captured copies of those files as the check packed them and compares the
    two content addresses. *)
type checked_files =
  | Same_as_checked  (** They are, and no other file is submitted. *)
  | Partly_checked of { unchecked : unchecked }
      (** They are, and the submission has other files, which the run did not
          see. *)
  | Differs_from_checked
      (** One of them was left out, or changed after the check read it. *)
  | Not_compared of { reference : string; reason : string }
      (** Each of them is named, but the submission holds no bytes for
          [reference], so the address is unknown. *)

type submitted_evidence_item =
  | Evidence_collaboration of
      { reference : string; content : string; sha256 : Agent_core_sha256.t }
  | Evidence_check of
      { reference : string
      ; run : (string * Yojson.Safe.t) list
      (** The members of one JSON object: the check run's record as it stood
          at submission. *)
      ; files : checked_files
      }
  | Evidence_note of string
  | Evidence_artifact of
      { reference : string
      ; content : string
      ; bytes : int
      (** Whole text up to the inline cap. There is no prefix-only state: a
          larger text is [Evidence_artifact_body]. *)
      }
  | Evidence_artifact_body of
      { reference : string
      ; blob : Tool_output.artifact_ref
      (** Text too large for the inline cap, stored whole in the
          content-addressed blob store at submission. The reference is what
          the sweep counts. *)
      }
  | Evidence_invalid_reference
  | Evidence_artifact_unreadable of
      { reference : string
      ; reason : evidence_read_failure
      }
  | Evidence_artifact_binary of
      { reference : string
      ; bytes : int
      ; sha256 : Agent_core_sha256.t
      ; format : binary_format
      ; body : string option
      }

type evidence_access_failure =
  | Completion_authority_identity_missing
  | Request_not_found
  | Request_header_invalid of string
  | Evidence_snapshot_invalid of string
  | Request_load_error of string
  | Request_scope_mismatch

type submitted_evidence_access =
  | Evidence_available of
      { request : request_header
      ; items : submitted_evidence_item list
      }
  | Evidence_unavailable of
      { request_id : string
      ; reason : evidence_access_failure
      }

val request_header_of_yojson :
  Yojson.Safe.t -> (request_header, string) result
val request_header_to_yojson : request_header -> Yojson.Safe.t

val submitted_evidence_item_fields :
  submitted_evidence_item -> (string * Yojson.Safe.t) list
val submitted_evidence_item_to_yojson : submitted_evidence_item -> Yojson.Safe.t
val submitted_evidence_item_of_yojson :
  Yojson.Safe.t -> (submitted_evidence_item, string) result

val submitted_evidence_blob_of_yojson :
  Yojson.Safe.t -> (Tool_output.artifact_ref option, string) result
(** The blob an item names, for the scan that decides which blobs are still
    referenced. [Error] is an [artifact_body] item that does not decode: it
    names a blob, and which one is unknown. An item of any other kind names
    none, so one that does not decode is [Ok None] too. A record an older build
    wrote can hold such an item. *)

val submitted_evidence_item_metadata_to_yojson :
  submitted_evidence_item -> Yojson.Safe.t

val submitted_evidence_access_to_yojson :
  submitted_evidence_access -> Yojson.Safe.t
val submitted_evidence_access_transport_to_yojson :
  submitted_evidence_access -> Yojson.Safe.t
val submitted_evidence_access_metadata_to_yojson :
  submitted_evidence_access -> Yojson.Safe.t

val submitted_evidence_snapshot_of_request_json :
  Yojson.Safe.t -> (submitted_evidence_item list, string) result
(** Decode the request's stored snapshot in order, stopping at the first
    malformed item. Header validation belongs to the caller. *)

val submitted_evidence_identity_lines :
  Yojson.Safe.t -> (string list, string) result

val evidence_read_failure_code : evidence_read_failure -> string
val evidence_access_failure_to_string :
  request_id:string -> evidence_access_failure -> string

val collaboration_reference : string -> (collaboration_kind * string) option

val check_reference : string -> string option
(** The run id of a [check:<run-id>] reference. *)

val check_reference_of_run_id : string -> string
val check_reference_form : string

val all_collaboration_kinds : collaboration_kind list

val collaboration_reference_form : collaboration_kind -> string
(** The accepted reference spelling for [kind], e.g. [board:<post-id>]. *)
val note_reference_prefix : string
(** Shared by identity rendering and the store's reference classifier. *)

val verification_evidence_max_bytes : int
(** The shared Tool_shard_limits ceiling used for snapshot content and delivery. *)
