(** What the verification request store holds, counted and not projected.

    [Dashboard_verification] lists each request for the Mission detail table.
    This asks the same directory for two numbers only, so it keeps its own
    {!Verification.listing} and the request row is never built. A request
    counts as readable under the same rule the listing applies,
    {!Verification.check_shown}, so the two totals agree. *)

type t =
  { total : int  (** Requests the current schema could read. *)
  ; unreadable : Verification.unreadable_request list
        (** Files it could not read, with the reason. One such file does not
            hide the others, so these are reported beside [total]. *)
  }

val read : base_path:string -> (t, string) result
(** [Error] is reserved for the request directory itself being unenumerable,
    where neither number is known. *)
