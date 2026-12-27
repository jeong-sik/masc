(** Whether the promises of a drawing are kept, and what became of them and of
    the page since the draft before. {!Design_records_laws.held} and
    {!Design_lines_laws.told} decide; here are only the numbers handed to them
    and the words that belong to their answers. *)

module Protocol = Design_studio_protocol

type verdict =
  | Kept
  | Broken of Protocol.reading list  (** By these, the worst first. *)
  | Not_measured
  | Not_comparable  (** The engine sent numbers that say nothing. *)

type judged = {
  bound : Protocol.bound;
  verdict : verdict;
  meant : Protocol.reading list;
      (** These lie outside, and whoever made the page wants them so. They break nothing. *)
}

val promises : Protocol.drawn -> judged list
(** In the order of the drawing. *)

val faults : Protocol.drawn -> int
(** The places that break what every design promises, and what the draft refers
    to that is not there. *)

type since = {
  newly : judged list;  (** Broken now. It was kept before, or nobody had promised it yet. *)
  still : (judged * int) list;
      (** Broken now as it was before, and in how many places it was. Those that
          were not told of before stand first. *)
  mended : judged list;  (** Broken before, and nothing breaks it now. *)
  asked : Protocol.changed list;
  followed : Protocol.changed list;
  unasked : Protocol.changed list;
  same : string list;
}

val since : before:Protocol.drawn -> after:Protocol.drawn -> edited:string list -> Protocol.difference -> since
