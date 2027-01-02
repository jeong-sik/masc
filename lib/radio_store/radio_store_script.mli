(** The scripts of the station: what presenters, newsreaders and guests want to
    say, from the moment that they hand it in until it is in the queue or given
    up. An editor reads each before it is recorded. [Radio_scripts_laws] says
    what may be done to one. *)

module Laws = Radio_scripts_laws

type review = {
  by : string;
  decision : Laws.decision;
  feedback : string option;
  suggestion : string option;
  decided_at : float;
}

type version = {
  revision : int;
  copy : Radio_store_copy.t;
  submitted_at : float;
  event : string option;  (** The one that brought it to its editor. *)
  beside : string option;
      (** The question whose answer the editor reads next to it. The answer
          itself is never copied: its guest may take it back. *)
  review : review option;
}

type kept = {
  script : Laws.script;
  channel : string;
  context : (string * Yojson.Safe.t) list;  (** The programme that it was written for. *)
  reason : string option;  (** Why it was given up. *)
  first_at : float;  (** When its first version was handed in. *)
  version : version;  (** The last one. *)
  voice : Radio_store_piece.kept option;  (** Its words in the playout. *)
  song : Radio_store_piece.kept option;
}

val state_to_string : Laws.state -> string
val decision_to_string : Laws.decision -> string
val decision_of_string : string -> Laws.decision option

(** {1 Questions} *)

val find : Radio_store_database.t -> string -> (kept option, string) result

val aired_pairs :
  Radio_store_database.t -> channel:string -> before:float -> ?script:string -> unit ->
  (((kept * Radio_store_tracks.kept), string) result list, string) result
(** A presenter's linked introduction and song, both marked finished on
    the same channel. Most recent first. The caller still has to check
    the review, length and credits for that exact revision. A malformed
    row is an inner error. A failure to read the database is an outer
    error and never returns a partial list. *)

val outstanding :
  Radio_store_database.t -> ?channel:string -> ?programme:string -> ?author:string -> unit ->
  (kept list, string) result
(** Those that wait for an editor or for their author, in the order in which
    they were written. *)

val listeners_first : kept list -> kept list
(** In each programme a listener's song goes before the presenter's own pick,
    unless an editor already has or accepted that pick. Others keep their order. *)

val in_line :
  Radio_store_database.t -> ?channel:string -> ?programme:string -> ?author:string -> unit ->
  (kept list, string) result
(** {!outstanding} without those that nobody could judge, {!listeners_first}.
    Their authors have them, but nothing waits for them. *)

val is_presenters : kept -> bool
(** Neither news nor the answer of a guest. *)

val channels : Radio_store_database.t -> (string list, string) result
(** Where some are outstanding. *)

val to_record : Radio_store_database.t -> channel:string -> (kept list, string) result
(** Those that an editor has accepted and that have no sound yet. *)

val at_the_head : Radio_store_database.t -> kept -> (bool, string) result
(** First script in line of the programme, including a rewrite, in the order of
    {!in_line}. Recordings go to the queue in this order. One that nobody could judge has no place in it. *)

val for_the_editor : Radio_store_database.t -> kept -> (bool, string) result
(** Whether an editor may read it now. What a patch was asked about is not for
    the editor, and nobody waits for it there. *)

val may_be_opened : Radio_store_database.t -> kept -> (bool, string) result
(** Whether a notice about it can be opened and acted on now. A script that came
    back from a patch does not wait for the ones before it, and neither does a
    presenter's. The others wait for their place with the editor. *)

val latest_words : Radio_store_database.t -> channel:string -> author:string -> (kept option, string) result
(** A presenter's first outstanding script, or else the last one they wrote. *)

val versions :
  Radio_store_database.t -> string -> ?before:int -> ?most:int -> unit -> (version list, string) result
(** Of one script, the last first. All of them without [most]. *)

val belongs :
  Radio_store_database.t -> channel:string option -> author:string option -> string -> (bool, string) result
(** Check a page cursor or an author's lookup in the requested scope
    without reading anyone else's text. *)

val all :
  Radio_store_database.t -> ?channel:string -> ?author:string -> ?before:string -> most:int -> unit ->
  (kept list, string) result
(** Latest first, including closed scripts. [before] is a position in
    the whole ledger. A reader's page checks [belongs] in its snapshot. *)

(** {1 What they keep} *)

val songs_kept : Radio_store_database.t -> channel:string -> (kept list, string) result
(** Those whose song nobody else may choose. *)

val requests_kept :
  Radio_store_database.t -> channel:string -> ?request:string -> unit -> (kept list, string) result
(** Those that answer a listener's request, or this one. *)

val promised : kept -> (string * Radio_store_piece.kept) option
(** Which request these queued words or their song answer. Only a pair's
    song is its answer. A script still in review has no such piece. *)

val queued_song :
  Radio_store_database.t -> channel:string -> station_songs:bool -> for_request:bool -> (bool, string) result
(** Whether a recording in the live queue reserves the next slot, with or
    without a script. A request only waits for another request. *)

val next_song_kept :
  Radio_store_database.t -> channel:string -> ?but:string -> stand_in:bool -> for_request:bool -> unit ->
  (bool, string) result
(** Whether an outstanding script has the next song. [but]: one that does not
    count. [stand_in]: see {!Laws.keeps_the_turn}. [for_request]: only another
    listener's song counts, since the presenter's own pick airs after it. *)

val of_story : Radio_store_database.t -> string -> (kept option, string) result
(** The one that keeps this story of the newsroom. *)

(** {1 In the queue} *)

val of_piece : Radio_store_database.t -> string -> (kept option, string) result
(** The script of these words, or of this song. *)

val follows_a_song : Radio_store_database.t -> string -> (bool, string) result
(** Whether these words are about the song that has just ended. *)

val invitations :
  Radio_store_database.t -> ((Radio_store_copy.invitation * Radio_store_piece.kept) list, string) result
(** The questions to guests that wait to be played. *)

val news_waits : Radio_store_database.t -> channel:string -> (bool, string) result

val only_news_waits : Radio_store_database.t -> channel:string -> ?reader:string -> unit -> (bool, string) result
(** Whether nothing else waits. News that [reader] speaks count as something
    else. *)

(** {1 Messages} *)

type sent = {
  signal : Radio_store_signal.kept;
  delivery : Laws.delivery;
}

val last_message : Radio_store_database.t -> string -> (sent option, string) result
(** The last message about a script to its editor or its author. *)

val may_still_help : Radio_store_database.t -> string -> until:float -> (bool, string) result
(** Whether somebody has that message, or can get it before [until]. *)

val invite_the_editor :
  Radio_store_database.writing -> installation:string -> kept -> ?instead_of:string -> ?recover:bool -> at:float -> unit ->
  (string, string) result
(** Sends the last version to the editor and gives the id of the signal.
    A revision handed to the patch or waiting for recording cannot be invited.
    [instead_of] names a previous signal. [recover] enables watching
    only a first invitation made on air with current settings. *)

val invite_first :
  Radio_store_database.writing -> installation:string -> station:Radio_station.Config.t ->
  current:bool -> kept -> at:float -> (string, string) result
(** First invitation of a revision, including a resubmission. Derive
    unread recovery from the current settings and the live writer.
    Use [instead_of] on [invite_the_editor] for a replacement. *)

val replaceable :
  Radio_store_database.t -> installation:string -> kept -> message:string -> (bool, string) result
(** Preflight an explicit reissue before starting any mutation. The
    latest outbox row must name the editor line and this exact revision. *)

val invite_again :
  Radio_store_database.writing -> installation:string -> string -> revision:int -> message:string -> at:float ->
  (string, string) result
(** The editor has lost that message, or never got it. *)

val recover_unread :
  Radio_store_database.writing -> installation:string -> channel:string -> enabled:bool -> outputs:string list ->
  pending:kept list -> current:(kept -> (bool, string) result) -> at:float -> (string list, string) result
(** After pruning expired drafts on this channel, recheck invitations
    confirmed on an earlier controller. [current] checks the programme
    and resources in the same transaction. A replacement is not watched.
    Return only the programme keys whose invitation was replaced so a
    caller can retire the correct presenter's outstanding calls. *)

val tell_the_author :
  Radio_store_database.writing -> kept -> queued:bool -> at:float -> (unit, string) result
(** It is in the queue, or it is to be written anew. *)

val for_delivery :
  Radio_store_database.t -> installation:string -> Radio_store_signal.kept -> (kept option, string) result
(** The current script for the last pending invitation or answer, on
    its original line. Match the editor's recorded event even after a
    second invitation for the same revision. Check in the reservation
    transaction. The caller still checks the programme, the guest's
    question and audio clearance. A queue notice alone does not say
    that the recording has survived expiry or cancellation. *)

val guest_wired : outputs:string list -> string -> (bool, string) result
(** Whether the invited guest has a panel line of their own. The guest
    need not have a presenter's script line. *)

val wired : outputs:string list -> string -> (bool, string) result
(** Whether the presenter and the editor both have a line for scripts.
    An empty list means the host has not reported the installed lines. *)

val brought_to_the_editor : Radio_store_database.t -> event:string -> (kept option, string) result
(** The script whose last version this event brought. *)

val brought_back :
  Radio_store_database.t -> installation:string -> event:string -> author:string -> (kept option, string) result
(** The script of which this event told its author, if that still holds. *)

(** {1 Changes} *)

val beside :
  Radio_store_database.t -> channel:string -> author:string -> Radio_store_copy.t ->
  (string option, string) result
(** The id of the latest turn with the same host and guest, only if
    that guest has answered and still shares the answer for review.
    A later, ineligible turn blocks all earlier turns. *)

val add :
  Radio_store_database.writing -> id:string -> channel:string -> author:string -> programme:string ->
  context:(string * Yojson.Safe.t) list -> Radio_store_copy.t -> at:float -> (kept, string) result

val revise :
  Radio_store_database.writing -> string -> revision:int -> Radio_store_copy.t -> at:float -> (kept, string) result
(** Its author wrote it anew. [revision] is the one that was sent back. *)

type verdict =
  | Accepts of { feedback : string option }
  | Wants_changes of { other_song : bool; feedback : string; suggestion : string option }

val assess : kept -> verdict -> by:string -> event:string -> (Laws.script, string) result
(** The decision this editor could make on this copy. [decide] also
    checks the revision and its place in the programme under the writer. *)

val decide :
  Radio_store_database.writing -> string -> revision:int -> verdict -> by:string -> event:string -> at:float ->
  (kept, string) result
(** Only somebody else than its author, whom [event] brought the script, may
    decide. *)

val ruled : Radio_store_database.writing -> kept -> verdict -> by:string -> at:float -> (kept, string) result
(** What was made of this very revision by whom the operator chose. [by] is
    kept where the name of an editor is. *)

val unanswered : Radio_store_database.writing -> kept -> (kept, string) result
(** Nobody could judge the words, so they go back to their author without a
    decision. *)

val asked_again : Radio_store_database.writing -> kept -> (kept, string) result
(** The same words wait for a judgment again. Refused when somebody judged
    them. *)

val recall_notices : Radio_store_database.writing -> kept -> at:float -> (unit, string) result
(** Nobody needs what was said about this script and has not left yet. *)

val dropped_question : string
(** The end of a question to a patch whose script was given up. *)

val credit :
  Radio_store_database.writing -> string -> Radio_store_copy.offer option -> (unit, string) result
(** Who offered the recording of its last version. *)

val queue :
  Radio_store_database.writing -> string -> revision:int -> voice:string -> ?song:string -> unit ->
  (kept, string) result
(** Its words have their sound, and these pieces are in the queue. *)

val withdraw : Radio_store_database.writing -> string -> reason:string -> at:float -> (bool, string) result
(** Gives it up. The question that it answers ends too, if nobody has answered
    it yet. [false] when its words were heard already or it was given up
    before. *)

val withdraw_channel :
  Radio_store_database.writing -> channel:string -> reason:string -> at:float -> (unit, string) result
(** Every script that nobody has heard. *)

type removal = Expired | Withdraw of string

val cancel_unplayed : Radio_store_database.writing -> string -> removal -> at:float -> (string list, string) result
(** The piece was cancelled. Take its companion off the queue and withdraw
    the script if its words were never heard. Return the ids removed here.
    Expiry does not give an unheard recording a new retention period. *)

val recover_notices : Radio_store_database.writing -> installation:string -> now:float -> (string list, string) result
(** On a restart, restore the event names of undelivered invitations and
    withdraw scripts left queued after their words expired. Return the
    ids of any companions that were still waiting. *)

(** {1 What was heard of them} *)

type opening = {
  heard : bool;  (** It has started. *)
  report : Radio_store_copy.report option;  (** What it was reviewed with. *)
}

val of_words : Radio_store_database.t -> string -> (kept option, string) result
(** The script whose words this line is the recording of. *)

val opening : Radio_store_database.t -> channel:string -> thread:string -> (opening option, string) result
(** The first question of a conversation. *)

val reply_draft :
  Radio_store_database.t -> Radio_store_ask.kept -> reader:string option -> (kept option, string) result
(** Match the review, channel, invitation and guest. Only a guest
    still awaiting a review or changes can resume this draft. *)

val was_accepted :
  Radio_store_database.t -> Radio_store_ask.kept -> Radio_store_piece.kept -> (bool, string) result
(** Whether this piece is the answer to the question, word for word as an editor
    accepted it. *)

type advice = {
  about : Radio_store_piece.kept;
  said : string;
  feedback : string option;
}

val last_answer :
  Radio_store_database.t -> Radio_store_ask.kept -> reader:string -> now:float -> (advice option, string) result
(** What the editor said of the guest's answer to the presenter's question
    before this one. Only for that guest and that editor. *)

type scope =
  | Since of float
  | In_thread of string  (** As a guest. *)

type correction = {
  of_ : string;
  revision : int;
  was_said : string;
  advised : string;
}

val last_correction :
  Radio_store_database.t -> channel:string -> author:string -> programme:string -> scope -> now:float ->
  (correction option, string) result
(** What the editor wanted to be changed in the words that the author said last,
    if that was the last change. *)
