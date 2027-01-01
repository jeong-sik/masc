(** The record of one signal that the station sends to a presenter. *)

module Laws = Radio_signals_laws

type payload = (string * Yojson.Safe.t) list

type kept = {
  id : string;
  binding : string;  (** The output that it was made for. *)
  back : string option;  (** The return line that it goes over instead. *)
  payload : payload;
  created_at : float;
  next_attempt_at : float;
  delivered_at : float option;
  receipt : string option;
  stopped : string option;  (** Why it is not sent any more. *)
  signal : Laws.signal;
}

val calendar_review : string
(** The editorial calendar on the private newsroom line. *)

val cue : string
(** The output that every presenter hears. *)

val request_received : string
(** Every listener request goes out here too, whoever is on air. The station
    does not choose who hears it. That is up to the cables. *)

val programme : string
(** The source of the news about a whole programme. *)

val programme_ended : string
(** The output, and the reason, for a programme whose report can be read now.
    The station does not choose who hears it or what they make of it. That is up to the
    cables. *)

val presenter_line : outputs:string list -> Laws.notice -> string option -> (string, string) result
(** The first line for this notice and presenter. An empty list means
    Patchbay has not reported the installed outputs yet. *)

val kind_to_string : Laws.kind -> string
val kind_of_string : string -> Laws.kind option

(** {1 Why a signal stopped} *)

val superseded : string
val primary_returned : string
val out_of_attempts : string
val preparation_unconfirmed : string
val preparation_expired : string

(** {1 Its name and what it says} *)

val digest : Yojson.Safe.t list -> (string, string) result

val id : binding:string -> Laws.kind -> key:string -> (string, string) result
(** Two requests with the same output, kind and key are for one signal. *)

val question_key : string -> string
val answer_key : string -> accepted:bool -> string
(** Use the same invitation and answer keys on both sides of airtime. *)

val event : installation:string -> output:string -> string -> (string, string) result
(** The event as which the host brings the signal with this id over an output. *)

val text_in : payload -> string -> string option

val says : payload -> string -> bool
(** Whether the payload has the word with [true]. *)

val song_tools : requests:bool -> story:bool -> string * Yojson.Safe.t
(** Operations offered while the presenter is listening to a song. *)

val without_story : kept -> kept
(** Reform the song cue for an ordinary introduction. The dispatcher
    needs proof that nobody could have received this signal yet. *)

val written : payload -> (string, string) result

val call : binding:string -> Laws.kind -> payload -> Laws.call
(** What the laws have to know of it. *)

val line : kept -> string
(** The output that it goes over. *)

(** {1 Rows} *)

val waiting : string
(** The condition of a signal that is neither delivered nor stopped. *)

val found : Radio_store_database.t -> string -> Addon_database.value list -> (kept list, string) result
(** Those for which the condition holds. *)

val last_delivery :
  Radio_store_database.t -> binding:string -> coalesce:string -> require_receipt:bool -> (kept option, string) result
(** Resolve the last timestamp, breaking ties by row id. With [require_receipt]
    exclude synthetic callbacks and rows without a receipt. *)

val last_receipt :
  Radio_store_database.t -> coalesce:string -> binding:string -> (kept option, string) result
(** The last actual acknowledgement on this line. An unsent request
    closed by [call_back] is not a delivery. Resolve ties by row id. *)

val rows_with :
  Radio_store_database.t -> string -> string -> Addon_database.value list -> ((kept * bool) list, string) result
(** [rows_with db extra condition values]: each with what the SQL expression
    [extra] says of it. Its values come first. *)

val find : Radio_store_database.t -> string -> (kept option, string) result

val save : Radio_store_database.writing -> kept -> (unit, string) result
(** Writes everything but what the signal says and where it goes. Of its state
    it writes [delivered_at] and [stopped]. *)
