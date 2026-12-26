(** Seats of official client accounts.

    An official client account declares [max-concurrent]: how many of its
    client processes may run at once. An account that declares the number has
    one scheduler while the server runs; an exact walk takes its seats from it
    ({!Llm_provider.Provider_admission.Scheduler_seats}).

    RFC exact-lane-walks-one-slot-list section 3.6. *)

val publish : (string * int) list -> unit
(** Make each number the allowance of its account's scheduler, the account
    given by its provider id. A new account gets a scheduler. An existing one
    is reconfigured when its number changed, so a seat taken before goes back
    to the scheduler it came from. Accounts left out keep their scheduler as
    it is. *)

val scheduler : provider_id:string -> Llm_provider.Slot_scheduler.t option
(** The account's scheduler, or [None] when no publish named the account. *)

val limiting : provider_id:string -> Llm_provider.Slot_scheduler.t option
(** What a call counts against that runs without a seat when nothing limits the
    account. A borrowing process always asks: the process that counts may have
    taken a number since this one read its configuration. *)

val borrow_from : (string -> Llm_provider.Slot_scheduler.lender) -> unit
(** From now on the seats of each account, given by its provider id, are
    borrowed from the process that counts them. A number published here says
    only that the account has seats.
    @raise Invalid_argument if this process counted slots before. *)
