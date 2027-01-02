(** What a patch is asked about a presenter's script, and what its answer does
    to the script. The station asks through the host and never learns who
    answered: the operator chooses that by the cable. *)

module Laws = Radio_scripts_laws

val output : string
(** The exact output that the patch listens to. It also stands in the script's
    records where the name of an editor used to. *)

type source = {
  url : string;
  not_fetched : string option;
      (** Why the question does not hold its text. [None]: it holds the text that
          the station itself fetched. *)
}

type question = { text : string; sources : source list }

(** Why nobody has judged the words. *)
type cause =
  | Fault of Laws.fault  (** There is an answer, but it does not say enough. *)
  | Invalid_output  (** No answer has the shape that was asked for. *)
  | Input_refused
  | Output_limit_reached
  | Answer_too_large
      (** The host keeps an answer that one call to the station cannot carry. It
          would say the same each time, so the question ends. *)
  | Outcome_unknown
  | Not_allowed
  | Request_id_reused

type outcome =
  | Ruled of Laws.decision
  | Unjudged of cause
  | Dropped  (** The script went on or was given up before an answer came. *)

type asked = {
  request_id : string;  (** Names the script, the revision and the round. *)
  script : string;
  revision : int;
  round : int;
  request : Yojson.Safe.t option;
      (** As the host reads it. Kept until the question ends, so that a worker
          that starts again asks in the same words. Afterwards only the host has
          it. *)
  sources : source list;
  asked_at : float;
  outcome : (outcome * float) option;
}

val outcome_to_string : outcome -> string

val find : Radio_store_database.t -> string -> (asked option, string) result

val of_script : Radio_store_database.t -> string -> revision:int -> (asked list, string) result
(** The rounds of one revision, the last first. *)

val open_ : Radio_store_database.t -> (asked list, string) result
(** The questions without an answer, in the order in which they were asked. *)

val on_its_way : Radio_store_database.t -> Radio_store_script.kept -> (bool, string) result
(** The question about its last revision has no answer yet, or approved the
    words. Nobody has to be reached for it. *)

type recording_consent
val same_consent : recording_consent -> recording_consent -> bool

type recording_status =
  | Authorized of recording_consent
  | Pending of { round : int; asked_at : float option }
  | Invalid
  | Not_approved

val recording_status :
  Radio_store_database.t -> Radio_store_script.kept -> (recording_status, string) result
(** Read the latest handoff in the same snapshot as the script. An
    approved copy awaiting another judgment keeps its place. [asked_at]
    is absent during source preparation. [Invalid] means the stored approval
    is contradicted by, or has lost, the records that would authorize it. *)

val recording_consent :
  Radio_store_database.t -> Radio_store_script.kept -> (recording_consent option, string) result
(** Read in the same snapshot as the current revision. An invitation and
    a patch are exclusive. Only a settled approval of the latest round
    can authorize a recording through a patch. [None] withholds the
    recording. Keep the consent for comparison when the recording returns. *)

val widest_request : Radio_store_script.kept -> string -> Yojson.Safe.t
(** The request with this text as the host would read it, with the longest id
    that a round of this revision can get. For measuring it before it is asked. *)

val ask :
  Radio_store_database.writing -> Radio_store_script.kept -> question -> at:float ->
  (asked, string) result
(** Asks about the last revision of a presenter's script that nobody has judged.
    A question that is still open stays as it is, with the words it had. A new
    one has to account for the source that the script cites. What its author
    was told before is called back. *)

val ask_again :
  Radio_store_database.writing -> Radio_store_script.kept -> question -> at:float ->
  (asked, string) result
(** The same words in a new round. Only when the last round ended without a
    judgment. *)

val settle :
  Radio_store_database.writing -> request_id:string -> Yojson.Safe.t -> at:float ->
  ((asked * Radio_store_script.kept) option, string) result
(** Takes a final result as the host delivers it, and moves the script.
    A successful result must name the answering patch and walk. An answer
    from a direct model slot cannot decide a script. Its
    author is told unless the script was approved. [None]
    for a question that this station never asked. A result that is delivered
    again, or that comes after the script went on, changes nothing. A status
    that ends no request, or an answer without its walk, is an [Error], and the
    question stays open. What the host adds to a refusal is kept and decides
    nothing. *)
