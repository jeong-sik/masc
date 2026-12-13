(** What the verification request store holds, counted from the shared listing.

    [Dashboard_verification] lists each request for the Mission detail table.
    This asks the same directory for two numbers only, sharing
    {!Verification_requests_page.summary_counts}'s {!Verification.listing} so
    cold summary and history reads coalesce into a single scan and agree on
    which requests are readable under {!Verification.check_shown}. *)

type t =
  { total : int  (** Requests the current schema could read. *)
  ; unreadable : Verification.unreadable_request list
        (** Files it could not read, with the reason. One such file does not
            hide the others, so these are reported beside [total]. *)
  }

val read : base_path:string -> (t, string) result
(** [Error] is reserved for the request directory itself being unenumerable,
    where neither number is known. *)
