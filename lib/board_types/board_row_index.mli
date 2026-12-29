(** What one Board JSONL file says about each ID: the row that counts, which is
    the ID's last row in the file, and where that row's line is.

    A file that loaded completely has one. Appending a row gives the next one,
    which shares all the other rows with the one before it, so asking what the
    file says about an ID does not read or decode the file again. *)

type 'row t

type span = {
  offset : int;
  length : int;
}
(** A line in the file, its newline included. *)

val empty : 'row t

val add : string -> 'row -> span:span option -> 'row t -> 'row t
(** [add id row ~span index] makes [row] the one that counts for [id]. [span]
    is [None] for a line the Board would not write that way itself (spaces
    around the object, no final newline): {!rewrite} encodes such a row again
    instead of copying its line. *)

val find : string -> 'row t -> 'row option

val fold : (string -> 'row -> 'acc -> 'acc) -> 'row t -> 'acc -> 'acc
(** In ascending order of ID. *)

val for_all : (string -> 'row -> bool) -> 'row t -> bool
val cardinal : 'row t -> int

val append : offset:int -> id:string -> line:string -> 'row -> 'row t -> 'row t
(** [append ~offset ~id ~line row index] is the index once [line], which encodes
    [row] and ends in a newline, is added to the end of the file [index]
    describes. [offset] is that file's size before the line. *)

type rewrite
(** A file to write in place of the one an index describes: which lines to copy
    from that file, and the text of the others. *)

val plan_rewrite :
  id:('row -> string) ->
  encode:('row -> string) ->
  'row list ->
  'row t ->
  rewrite * 'row t
(** [plan_rewrite ~id ~encode rows index] is the file that holds [rows] and
    nothing else, with its index. A row that is the very value [index] holds
    keeps its line; [encode] gives the line of any other, newline included.
    Pure when [encode] is, so a pool domain can run it. *)

val rewritten : rewrite -> file:string -> string
(** The bytes of the new file. [file] is the whole file the planned index
    describes. *)
